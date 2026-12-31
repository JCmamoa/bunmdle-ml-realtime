import os
from contextlib import asynccontextmanager
from datetime import datetime
from typing import Any, Literal

from fastapi import FastAPI, Header, HTTPException, status
from pydantic import BaseModel, Field, field_validator
import redis.asyncio as redis

API_KEY = os.getenv("EVENT_API_KEY", "")
QUEUE_URL = os.getenv("QUEUE_URL", "redis://localhost:6379/0")
QUEUE_NAME = os.getenv("QUEUE_NAME", "events")
redis_client = redis.from_url(QUEUE_URL, decode_responses=True)


@asynccontextmanager
async def lifespan(_: FastAPI):
    yield
    await redis_client.aclose()


app = FastAPI(title="Event Gateway", lifespan=lifespan)


class DataQuality(BaseModel):
    missing_rate: float | None = Field(default=None, ge=0, le=1)
    notes: str = ""


class Event(BaseModel):
    event_id: str = Field(min_length=1)
    entity_id: str = Field(min_length=1)
    event_time: datetime
    pipeline_stage: Literal[
        "raw_ingested",
        "cleaned_ready",
        "features_ready",
        "model_metrics",
        "scoring_output",
    ]
    model_version: str = Field(min_length=1)
    feature_version: str = Field(min_length=1)
    batch_id: str = Field(min_length=1)
    data_quality: DataQuality
    payload: dict[str, Any]

    @field_validator("event_time")
    @classmethod
    def event_time_must_include_timezone(cls, value: datetime) -> datetime:
        if value.tzinfo is None or value.utcoffset() is None:
            raise ValueError("event_time must include a timezone")
        return value


@app.get("/health")
async def health():
    await redis_client.ping()
    return {"status": "ok"}


@app.post("/events", status_code=status.HTTP_202_ACCEPTED)
async def publish_event(evt: Event, authorization: str = Header(default="")):
    if not API_KEY or authorization != f"Bearer {API_KEY}":
        raise HTTPException(status_code=status.HTTP_401_UNAUTHORIZED, detail="Invalid API key")
    await redis_client.xadd(QUEUE_NAME, {"payload": evt.model_dump_json()})
    return {"status": "queued", "event_id": evt.event_id}
