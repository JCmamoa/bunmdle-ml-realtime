import asyncio
import json
import logging
import math
import os
import re
import socket
from datetime import datetime, timezone

import asyncpg
import redis.asyncio as redis
from redis.exceptions import ResponseError
from motor.motor_asyncio import AsyncIOMotorClient
from tenacity import retry, wait_exponential, stop_after_attempt

QUEUE_URL = os.getenv("QUEUE_URL", "redis://localhost:6379/0")
QUEUE_NAME = os.getenv("QUEUE_NAME", "events")
QUEUE_GROUP = os.getenv("QUEUE_GROUP", "projectors")
SQL_DSN = os.getenv("SQL_DSN", "")
SQL_SCHEMA = os.getenv("SQL_SCHEMA", "serving")
MONGO_URI = os.getenv("MONGO_URI", "mongodb://localhost:27017")
MONGO_DB = os.getenv("MONGO_DB", "ml_events")
PENDING_IDLE_MS = 60_000
BATCH_SIZE = 10

logger = logging.getLogger(__name__)


def parse_ts(ts: str) -> datetime:
    event_time = datetime.fromisoformat(ts.replace("Z", "+00:00"))
    if event_time.tzinfo is None or event_time.utcoffset() is None:
        raise ValueError("event_time must include a timezone")
    return event_time.astimezone(timezone.utc)


def validate_sql_schema(schema: str) -> str:
    if not re.fullmatch(r"[a-z_][a-z0-9_]{0,62}", schema):
        raise ValueError("SQL_SCHEMA must be a lowercase PostgreSQL identifier")
    if schema != "serving":
        raise ValueError("The bundled relational DDL supports only SQL_SCHEMA=serving")
    return schema


async def ensure_consumer_group(redis_client):
    try:
        await redis_client.xgroup_create(QUEUE_NAME, QUEUE_GROUP, id="0-0", mkstream=True)
    except ResponseError as exc:
        if not str(exc).startswith("BUSYGROUP"):
            raise


async def ensure_mongo_indexes(mongo_db):
    await mongo_db.events.create_index("event_id", unique=True)
    await mongo_db.events.create_index([("pipeline_stage", 1), ("event_time", -1)])


@retry(
    wait=wait_exponential(min=1, max=10),
    stop=stop_after_attempt(5),
    reraise=True,
)
async def handle_event(pool, mongo_db, evt: dict, schema: str):
    event_id = evt["event_id"]
    event_time = parse_ts(evt["event_time"])

    async with pool.acquire() as conn:
        async with conn.transaction():
            exists = await conn.fetchval(
                f"SELECT 1 FROM {schema}.processed_events WHERE event_id=$1", event_id
            )
            if exists:
                return

            await mongo_db.events.update_one(
                {"event_id": event_id},
                {"$setOnInsert": evt},
                upsert=True,
            )

            if evt["pipeline_stage"] == "scoring_output":
                score = float(evt["payload"]["score"])
                if not math.isfinite(score) or not 0 <= score <= 1:
                    raise ValueError("scoring_output payload.score must be between 0 and 1")
                await conn.execute(
                    f"""INSERT INTO {schema}.fact_scores
                        (entity_id, event_time, model_version, feature_version, score)
                        VALUES ($1, $2, $3, $4, $5)""",
                    evt["entity_id"],
                    event_time,
                    evt["model_version"],
                    evt["feature_version"],
                    score,
                )
            elif evt["pipeline_stage"] == "model_metrics":
                auc = float(evt["payload"]["auc"])
                if not math.isfinite(auc) or not 0 <= auc <= 1:
                    raise ValueError("model_metrics payload.auc must be between 0 and 1")
                await conn.execute(
                    f"""INSERT INTO {schema}.fact_model_metrics
                        (event_id, entity_id, event_time, model_version,
                         feature_version, model_name, metric_name, metric_value)
                        VALUES ($1, $2, $3, $4, $5, $6, $7, $8)""",
                    event_id,
                    evt["entity_id"],
                    event_time,
                    evt["model_version"],
                    evt["feature_version"],
                    str(evt["payload"].get("model", "unknown")),
                    "auc",
                    auc,
                )

            await conn.execute(
                f"""INSERT INTO {schema}.processed_events (event_id, event_time)
                    VALUES ($1, $2)""",
                event_id,
                event_time,
            )


async def process_messages(redis_client, pool, mongo_db, messages, schema: str):
    for message_id, fields in messages:
        payload = fields.get("payload")
        if payload is None:
            raise ValueError(f"Stream message {message_id} has no payload")
        event = json.loads(payload)
        await handle_event(pool, mongo_db, event, schema)
        await redis_client.xack(QUEUE_NAME, QUEUE_GROUP, message_id)
        await redis_client.xdel(QUEUE_NAME, message_id)


async def main():
    schema = validate_sql_schema(SQL_SCHEMA)
    if not SQL_DSN:
        raise ValueError("SQL_DSN must be configured")

    redis_client = redis.from_url(QUEUE_URL, decode_responses=True)
    mongo = AsyncIOMotorClient(MONGO_URI)
    pool = None
    try:
        pool = await asyncpg.create_pool(dsn=SQL_DSN, min_size=1, max_size=5)
        mongo_db = mongo[MONGO_DB]
        await ensure_consumer_group(redis_client)
        await ensure_mongo_indexes(mongo_db)
        consumer = f"{socket.gethostname()}-{os.getpid()}"
        logger.info("Projector started consumer=%s stream=%s", consumer, QUEUE_NAME)
        pending_cursor = "0-0"

        while True:
            claimed = await redis_client.xautoclaim(
                QUEUE_NAME,
                QUEUE_GROUP,
                consumer,
                min_idle_time=PENDING_IDLE_MS,
                start_id=pending_cursor,
                count=BATCH_SIZE,
            )
            pending_cursor = claimed[0]
            messages = claimed[1]
            if not messages:
                response = await redis_client.xreadgroup(
                    QUEUE_GROUP,
                    consumer,
                    streams={QUEUE_NAME: ">"},
                    count=BATCH_SIZE,
                    block=5_000,
                )
                messages = response[0][1] if response else []
            await process_messages(redis_client, pool, mongo_db, messages, schema)
    finally:
        if pool is not None:
            await pool.close()
        mongo.close()
        await redis_client.aclose()


if __name__ == "__main__":
    logging.basicConfig(
        level=os.getenv("LOG_LEVEL", "INFO").upper(),
        format="%(asctime)s %(levelname)s %(name)s %(message)s",
    )
    asyncio.run(main())
