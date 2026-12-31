# MongoDB Collections

- `events`: one document per event; key fields: event_id, pipeline_stage, event_time.
- Unique index on `event_id` enforces idempotent event storage.
- Compound index on `{ pipeline_stage: 1, event_time: -1 }` supports filtered audit queries.
- The projector uses an upsert so retries after a SQL failure do not duplicate event documents.
- Retention: keep raw events per compliance; consider TTL indexes for transient streams.
