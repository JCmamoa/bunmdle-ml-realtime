# MongoDB Event Store

The projector stores the incoming event document in the `events` collection in the `ml_events` database. MongoDB provides the event-level audit/replay record; analytical score and metric tables are projected separately to PostgreSQL.

## Collection and indexes

| Collection | Key fields | Purpose |
| --- | --- | --- |
| `events` | `event_id`, `entity_id`, `pipeline_stage`, `event_time`, `payload` | Retain the event as received for audit and replay. |

The projector creates these indexes at startup:

- Unique index on `event_id` to prevent duplicate event documents.
- Compound index on `{ pipeline_stage: 1, event_time: -1 }` for stage-filtered, newest-first queries.

Writes use an upsert keyed by `event_id`. A retry after a SQL error therefore does not create a second event document.

## Example event document

```json
{
  "event_id": "demo-score-001",
  "entity_id": "demo-entity-001",
  "event_time": "2026-12-31T12:00:00Z",
  "pipeline_stage": "scoring_output",
  "model_version": "1.0.0",
  "feature_version": "1.0.0",
  "batch_id": "demo",
  "data_quality": {
    "missing_rate": 0,
    "notes": "Documentation example"
  },
  "payload": {
    "score": 0.73
  }
}
```

## Query examples

Find the latest scoring events:

```javascript
db.events.find(
  { pipeline_stage: "scoring_output" },
  { _id: 0, event_id: 1, entity_id: 1, event_time: 1, "payload.score": 1 }
).sort({ event_time: -1 }).limit(10)
```

Count events by pipeline stage:

```javascript
db.events.aggregate([
  { $group: { _id: "$pipeline_stage", event_count: { $sum: 1 } } },
  { $sort: { _id: 1 } }
])
```

Run a local count from the repository root:

```bash
docker compose exec mongo mongosh ml_events --quiet \
  --eval 'db.events.countDocuments({})'
```

## Retention and security

Set retention according to the applicable compliance and operational requirements. TTL indexes are suitable only when event deletion after a defined period is explicitly permitted. The bundled local MongoDB has no authentication; do not expose it or use this configuration for production.
