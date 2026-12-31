# ML Real-Time PBI Bundle

## Overview
R produces pipeline events to a FastAPI gateway. The gateway authenticates with an API key and appends events to a Redis Stream. The asynchronous projector consumes the stream, stores events in MongoDB for audit/replay, and projects scores and model metrics into PostgreSQL for Power BI.

## Local setup

Open this directory (the one containing this README) as the VS Code workspace.
The local gateway port is configurable with `GATEWAY_PORT` (default `8001` in this bundle).

1. Run `make env`, then replace `EVENT_API_KEY=REPLACE_ME` in `.env`.
2. Run `make venv` and `make r-deps`.
3. Run `make infra` to start Redis, PostgreSQL, and MongoDB with Docker Compose.
4. Run `make db-init` to create/upgrade the serving schema.
5. Run `make services` to start the gateway and projector. Use `Ctrl+C` to stop both.
6. In another terminal, run `make smoke`, then `make r-pipeline`.

The VS Code compound configuration **Services (Gateway + Projector)** can replace step 5 when debugging. Infrastructure must still be running, and `.env` must contain a non-placeholder API key and a valid `SQL_DSN`.

## Event delivery and projection

- Redis Streams provide consumer-group delivery. Messages are acknowledged and removed only after MongoDB and PostgreSQL processing succeeds; pending messages are reclaimed after 60 seconds.
- MongoDB `events.event_id` has a unique index, and writes use upsert so retries do not duplicate event documents.
- PostgreSQL `serving.processed_events` makes projections idempotent. `scoring_output` populates `serving.fact_scores`; `model_metrics` populates `serving.fact_model_metrics`.
- Event times are timezone-aware at ingestion and stored as PostgreSQL `TIMESTAMPTZ`.
- `make smoke` checks the authenticated gateway enqueue path; it does not wait for downstream projection.

## Notes
- The included Docker Compose setup is for local development: PostgreSQL uses the default `postgres/postgres` credentials, and MongoDB/Redis have no authentication. Configure credentials, TLS, backups, and production secret management before deployment.
- R scripts use the UCI Adult dataset and require network access on first extraction.
- Power BI can use `serving.fact_scores` and `serving.vw_scores_last_1h` for scores, and `serving.fact_model_metrics` for model metrics.
