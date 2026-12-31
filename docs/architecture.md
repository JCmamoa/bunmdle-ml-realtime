# Architecture and Event Flow

The R pipeline sends validated events to the FastAPI gateway. The gateway places them on a Redis Stream and returns `202 Accepted`; the projector consumes the stream asynchronously, archives each event in MongoDB, and writes score or model-metric projections to PostgreSQL.

## Component architecture

```mermaid
flowchart LR
    subgraph Pipeline["R ML pipeline"]
        Extract["01 extraction"]
        Clean["02 cleaning and features"]
        Train["03 training and evaluation"]
        Score["04 scoring"]
        Extract --> Clean --> Train --> Score
    end

    subgraph Ingress["Event ingress"]
        Gateway["FastAPI gateway"]
        Redis[("Redis Stream")]
        Gateway -->|"XADD"| Redis
    end

    subgraph Projection["Asynchronous projection"]
        Worker["Projector worker"]
        Mongo[("MongoDB event archive")]
        Postgres[("PostgreSQL serving schema")]
        Redis -->|"consumer group"| Worker
        Worker -->|"upsert by event_id"| Mongo
        Worker -->|"scores and metrics"| Postgres
    end

    PowerBI["Power BI"]
    Extract & Clean & Train & Score -->|"Bearer-authenticated JSON"| Gateway
    Postgres -->|"fact tables and recent-score view"| PowerBI
```

## Event sequence

```mermaid
sequenceDiagram
    autonumber
    participant R as R pipeline
    participant GW as FastAPI gateway
    participant RS as Redis Stream
    participant PR as Projector
    participant MG as MongoDB
    participant PG as PostgreSQL

    R->>GW: POST /events with bearer token and JSON
    alt Missing or invalid API key
        GW-->>R: 401 Unauthorized
    else Valid event
        GW->>GW: Validate event contract and timestamp
        GW->>RS: XADD event
        GW-->>R: 202 Accepted
    end

    PR->>RS: Read or reclaim pending message
    RS-->>PR: Event payload
    PR->>PG: Begin transaction and check processed_events
    alt Event already projected
        PR->>PG: Commit without inserting a second projection
    else New event
        PR->>MG: Upsert event by event_id
        opt pipeline_stage is scoring_output
            PR->>PG: Insert row in fact_scores
        end
        opt pipeline_stage is model_metrics
            PR->>PG: Insert row in fact_model_metrics
        end
        PR->>PG: Insert processed_events record and commit
    end
    PR->>RS: Acknowledge and delete message after success
```

## Storage responsibilities

| Store | Objects | Responsibility |
| --- | --- | --- |
| Redis | `events` stream and `projectors` consumer group | Buffer events and track delivery for asynchronous processing. |
| MongoDB | `ml_events.events` | Preserve the full event document for audit and replay; writes are upserted by `event_id`. |
| PostgreSQL | `serving.processed_events` | Record projected event IDs to prevent duplicate relational output. |
| PostgreSQL | `serving.fact_scores`, `serving.fact_model_metrics`, `serving.vw_scores_last_1h` | Expose score rows, model metrics, and minute-level aggregates to analytics consumers. |

The PostgreSQL transaction does not include the MongoDB write. MongoDB upserts make retries safe for duplicate documents, but this dual-store flow is not a distributed atomic transaction. The included configuration is intended for local demonstration, not production deployment.
