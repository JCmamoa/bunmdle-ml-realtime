import json
import unittest
from unittest.mock import AsyncMock, patch

from pydantic import ValidationError
from redis.exceptions import ResponseError

from services.gateway.main import Event
from services.projector.main import (
    ensure_consumer_group,
    parse_ts,
    process_messages,
    validate_sql_schema,
)


def sample_event(event_time="2026-12-31T00:00:00Z"):
    return {
        "event_id": "event-1",
        "entity_id": "entity-1",
        "event_time": event_time,
        "pipeline_stage": "raw_ingested",
        "model_version": "1.0.0",
        "feature_version": "1.0.0",
        "batch_id": "batch-1",
        "data_quality": {"missing_rate": 0, "notes": ""},
        "payload": {},
    }


class EventContractTests(unittest.TestCase):
    def test_event_requires_timezone_aware_timestamp(self):
        Event.model_validate(sample_event())

        with self.assertRaises(ValidationError):
            Event.model_validate(sample_event("2026-12-31T00:00:00"))

    def test_projector_normalizes_timestamp_to_utc(self):
        self.assertEqual(
            parse_ts("2026-12-31T03:00:00+03:00").isoformat(),
            "2026-12-31T00:00:00+00:00",
        )

    def test_sql_schema_must_be_a_safe_identifier(self):
        self.assertEqual(validate_sql_schema("serving"), "serving")
        with self.assertRaises(ValueError):
            validate_sql_schema("serving; DROP TABLE events")
        with self.assertRaises(ValueError):
            validate_sql_schema("analytics")


class StreamAcknowledgementTests(unittest.IsolatedAsyncioTestCase):
    async def test_only_ignores_existing_consumer_group_error(self):
        redis_client = AsyncMock()
        redis_client.xgroup_create.side_effect = ResponseError(
            "BUSYGROUP Consumer Group name already exists"
        )
        await ensure_consumer_group(redis_client)

        redis_client.xgroup_create.side_effect = ResponseError("WRONGTYPE")
        with self.assertRaisesRegex(ResponseError, "WRONGTYPE"):
            await ensure_consumer_group(redis_client)

    async def test_acknowledges_only_after_successful_projection(self):
        redis_client = AsyncMock()
        message = ("1-0", {"payload": json.dumps(sample_event())})

        with patch(
            "services.projector.main.handle_event",
            new_callable=AsyncMock,
        ) as handle_event:
            await process_messages(redis_client, object(), object(), [message], "serving")

        handle_event.assert_awaited_once()
        redis_client.xack.assert_awaited_once_with("events", "projectors", "1-0")
        redis_client.xdel.assert_awaited_once_with("events", "1-0")

    async def test_leaves_failed_message_pending(self):
        redis_client = AsyncMock()
        message = ("1-0", {"payload": json.dumps(sample_event())})

        with patch(
            "services.projector.main.handle_event",
            new_callable=AsyncMock,
            side_effect=RuntimeError("projection failed"),
        ):
            with self.assertRaisesRegex(RuntimeError, "projection failed"):
                await process_messages(redis_client, object(), object(), [message], "serving")

        redis_client.xack.assert_not_awaited()
        redis_client.xdel.assert_not_awaited()


if __name__ == "__main__":
    unittest.main()
