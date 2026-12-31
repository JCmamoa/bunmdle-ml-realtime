# Power BI Data Dictionary

The projector writes analytical outputs to the PostgreSQL `serving` schema. Timestamps are stored as `TIMESTAMPTZ`; event times are normalized to UTC.

## `serving.fact_scores`

One row per projected `scoring_output` event.

| Column | Meaning |
| --- | --- |
| `entity_id` | Identifier for the entity that was scored. |
| `event_time` | Time the source event occurred, stored with timezone. |
| `model_version` | Model version reported by the producer. |
| `feature_version` | Feature-set version reported by the producer. |
| `score` | Model-predicted probability, constrained by the projector to `[0, 1]`. |

Example: inspect the newest scores.

```sql
SELECT entity_id, event_time, model_version, feature_version, score
FROM serving.fact_scores
ORDER BY event_time DESC
LIMIT 20;
```

## `serving.vw_scores_last_1h`

Minute-level aggregates from `fact_scores` for the previous hour. The view exposes:

| Column | Meaning |
| --- | --- |
| `minute` | Event time truncated to the minute. |
| `avg_score` | Average score in that minute. |
| `cnt` | Number of score rows in that minute. |

Example:

```sql
SELECT minute, avg_score, cnt
FROM serving.vw_scores_last_1h
ORDER BY minute;
```

## `serving.fact_model_metrics`

One row per model metric event and metric name. The current R pipeline emits the `auc` metric.

| Column | Meaning |
| --- | --- |
| `event_id` | Source event identifier. |
| `entity_id` | Entity or dataset identifier associated with the metric. |
| `event_time` | Metric event time. |
| `model_version`, `feature_version` | Model and feature lineage. |
| `model_name` | Model reported by the producer, such as `randomForest`. |
| `metric_name` | Metric identifier; currently `auc`. |
| `metric_value` | Metric value, constrained by the projector to `[0, 1]`. |

Example:

```sql
SELECT model_name, metric_name, metric_value, event_time
FROM serving.fact_model_metrics
ORDER BY event_time DESC;
```

`serving.processed_events` is an operational idempotency table used by the projector; it is not intended as a Power BI fact table.
