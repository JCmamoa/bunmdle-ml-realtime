# MLRealTime

Real-time machine-learning pipeline for Power BI.

A portfolio-ready demonstration of an end-to-end ML workflow: an R pipeline prepares data, trains a model, and emits events; a FastAPI gateway queues them in Redis; an asynchronous projector stores the event history in MongoDB and analytical outputs in PostgreSQL for Power BI.

> **Scope:** This repository is a local development and demonstration bundle, not a production service. It uses the UCI Adult dataset and a Random Forest model. Do not use the sample model or data to make decisions about real people.

## Problem addressed and solution

### Problem

An ML workflow can successfully extract data, train a model, and produce scores while still leaving operational gaps: outputs are scattered across pipeline artifacts, downstream consumers lack a consistent event contract, and reporting systems do not have a dependable path to receive auditable scores and model metrics.

### Solution

This project connects the R pipeline to analytics through a validated, asynchronous event flow. The gateway authenticates and queues events, the projector stores the event history in MongoDB and analytical score/metric rows in PostgreSQL, and Power BI reads the serving tables and recent-score view.

<!-- mermaid-checked: no \n, no em-dash/en-dash, no {} in labels, subgraphs are id["label"], arrows are -->|"label"|, all subgraphs closed by end, ids unique -->
```mermaid
flowchart LR
    subgraph Problem["Problem"]
        pArtifacts["Pipeline outputs are local artifacts"]
        pContract["No shared event contract"]
        pReporting["Scores and metrics lack a reliable BI path"]
        pArtifacts --> pContract --> pReporting
    end
    subgraph Solution["Project Solution"]
        sPipeline["R pipeline emits versioned events"]
        sGateway["FastAPI validates and authenticates"]
        sStream[("Redis buffers events")]
        sProjector["Async projector"]
        sMongo[("MongoDB event history")]
        sPostgres[("PostgreSQL serving tables")]
        sPowerBI["Power BI dashboards"]
        sPipeline --> sGateway
        sGateway --> sStream
        sStream --> sProjector
        sProjector --> sMongo
        sProjector --> sPostgres
        sPostgres --> sPowerBI
    end
    pReporting -->|"addressed by"| sPipeline
```

**Outcome:** a demonstrable path from model execution to BI-ready data, with event history for audit/replay and version metadata for traceability. The project demonstrates the integration pattern; it does not claim production availability or a real-time service-level guarantee.

## Project at a glance

<!-- mermaid-checked: no \n, no em-dash/en-dash, no {} in labels, subgraphs are id["label"], arrows are -->|"label"|, all subgraphs closed by end, ids unique -->
```mermaid
flowchart LR
    UCI["UCI Adult dataset"] -->|"download"| R["R pipeline"]
    R -->|"authenticated JSON events"| API["FastAPI gateway"]
    API -->|"append"| Redis[("Redis Stream")]
    Redis -->|"consumer group"| Worker["Async projector"]
    Worker -->|"event audit and replay"| Mongo[("MongoDB")]
    Worker -->|"scores and metrics"| Postgres[("PostgreSQL serving schema")]
    Postgres -->|"Power BI connector"| BI["Power BI reports"]
```

See [docs/architecture.md](docs/architecture.md) for the application architecture and event sequence.

### End-to-end flow

1. `scripts_r/01_extraction.R` downloads the dataset and emits `raw_ingested`.
2. `scripts_r/02_clean_features.R` cleans and encodes data, saves processed files, and emits `cleaned_ready` and `features_ready`.
3. `scripts_r/03_train_eval.R` trains a Random Forest, saves the model and AUC, and emits `model_metrics`.
4. `scripts_r/04_scoring_stream.R` scores 50 sampled rows and emits `scoring_output` events.
5. The gateway validates and authenticates each event before adding it to a Redis Stream.
6. The projector consumes events, stores the event document in MongoDB, and writes score or metric projections to PostgreSQL. Successfully processed stream messages are acknowledged and removed.
7. Power BI can read the PostgreSQL serving tables and the recent-score view.

## Prerequisites

- Docker Engine with the Docker Compose plugin
- Python 3 and `python3 -m venv`
- R and `Rscript`
- GNU Make, `curl`, and `psql`
- Network access for the first UCI dataset download and R package installation

## Run the complete local demo

Run commands from the directory containing this README.

### 1. Configure the environment

```bash
make env
```

Edit `.env` and replace `EVENT_API_KEY=REPLACE_ME` with a non-placeholder local value. The sample PostgreSQL DSN and service URLs are configured for the included Docker Compose setup. Do not reuse the sample credentials outside local development.

### 2. Install Python and R dependencies

```bash
make venv
make r-deps
```

The Python dependencies are pinned in the two `services/*/requirements.txt` files. The R package list is defined in the `r-deps` Make target.

### 3. Start databases and initialize PostgreSQL

```bash
make infra
make db-init
```

`make infra` waits for Redis, PostgreSQL, and MongoDB health checks. `make db-init` applies `services/projector/ddl_relational.sql` to the `serving` schema.

### 4. Start the gateway and projector

In terminal 1:

```bash
make services
```

Leave it running. Stop both services with `Ctrl+C`. The VS Code compound launch configuration named **Services (Gateway + Projector)** can be used instead.

### 5. Exercise the API and run the ML pipeline

In terminal 2, send a lightweight enqueue smoke test:

```bash
make smoke
```

Expected response: `HTTP 202`. This confirms the authenticated gateway enqueue path; it does **not** wait for MongoDB or PostgreSQL projection.

Then run the complete extraction-to-scoring workflow:

```bash
make r-pipeline
```

The extraction step needs internet access on its first run. The pipeline writes intermediate artifacts under `data/raw/`, `data/processed/`, and `data/serving/`, and sends events to the gateway. Because projection is asynchronous, allow the projector time to catch up before querying PostgreSQL.

### 6. Run the contract tests

With the virtual environment installed:

```bash
make test
```

The tests cover event timestamp validation, schema-name validation, stream group handling, and acknowledgement behavior.

## Compile and check source manually

From the project directory, run:

```bash
make compile
```

This compiles the Python modules and checks the R scripts' syntax. It does not start services, access the database, or run the ML pipeline.

## Send an event directly

The gateway accepts `POST /events` with a bearer API key. `event_time` must include a timezone. `pipeline_stage` must be one of `raw_ingested`, `cleaned_ready`, `features_ready`, `model_metrics`, or `scoring_output`.

Export the local settings in a Bash terminal:

```bash
set -a
. ./.env
set +a
```

Example scoring event (use a new `event_id` for each independent event):

```bash
curl -i -X POST "http://localhost:${GATEWAY_PORT:-8001}/events" \
  -H "Content-Type: application/json" \
  -H "Authorization: Bearer ${EVENT_API_KEY}" \
  -d '{
    "event_id": "demo-score-001",
    "entity_id": "demo-entity-001",
    "event_time": "2026-12-31T12:00:00Z",
    "pipeline_stage": "scoring_output",
    "model_version": "1.0.0",
    "feature_version": "1.0.0",
    "batch_id": "demo",
    "data_quality": {"missing_rate": 0, "notes": "Documentation example"},
    "payload": {"score": 0.73}
  }'
```

Expected HTTP status: `202 Accepted`. A successful response means the event was queued, not necessarily projected yet. For a model metric event, use `pipeline_stage: "model_metrics"` and include `payload: {"model": "randomForest", "auc": 0.82}`. Both `score` and `auc` must be between 0 and 1.

Check gateway health with:

```bash
curl -fsS "http://localhost:${GATEWAY_PORT:-8001}/health"
```

The health endpoint also pings Redis.

## Verify the projection

Load `.env` as above, then query the local PostgreSQL instance:

```bash
psql "$SQL_DSN" -c \
  "SELECT entity_id, event_time, model_version, feature_version, score
   FROM serving.fact_scores
   ORDER BY event_time DESC
   LIMIT 10;"
```

Recent minute-level aggregates:

```bash
psql "$SQL_DSN" -c \
  "SELECT minute, avg_score, cnt
   FROM serving.vw_scores_last_1h
   ORDER BY minute DESC;"
```

Model metrics:

```bash
psql "$SQL_DSN" -c \
  "SELECT model_name, metric_name, metric_value, event_time
   FROM serving.fact_model_metrics
   ORDER BY event_time DESC
   LIMIT 10;"
```

Inspect the MongoDB event count:

```bash
docker compose exec mongo mongosh ml_events --quiet \
  --eval 'db.events.countDocuments({})'
```

## Connect Power BI

Use the PostgreSQL connector with the local Compose settings:

| Setting | Local value |
| --- | --- |
| Host | `localhost` |
| Port | `5433` |
| Database | `servingdb` |
| Username | `postgres` |
| Password | `postgres` |
| Schema | `serving` |

Useful objects are `fact_scores`, `vw_scores_last_1h`, and `fact_model_metrics`. See [data_dictionary.md](powerbi/data_dictionary.md) for field meanings and example queries. These credentials are for local development only.

## Configuration reference

| Variable | Purpose | Local default |
| --- | --- | --- |
| `EVENT_API_KEY` | Bearer token required by the gateway | Must be set in `.env` |
| `GATEWAY_PORT` | HTTP port for FastAPI | `8001` |
| `EVENT_GATEWAY_URL` | URL used by the R scripts | `http://localhost:8001/events` |
| `QUEUE_URL`, `QUEUE_NAME`, `QUEUE_GROUP` | Redis connection and stream/group names | Local Redis, `events`, `projectors` |
| `SQL_DSN`, `SQL_SCHEMA` | PostgreSQL connection and serving schema | Local Compose DSN, `serving` |
| `MONGO_URI`, `MONGO_DB` | MongoDB connection and database | Local MongoDB, `ml_events` |
| `MODEL_VERSION`, `FEATURE_VERSION`, `BATCH_ID` | Event lineage metadata emitted by R | `1.0.0`, `1.0.0`, `initial` |

The relational DDL currently supports `SQL_SCHEMA=serving` only.

## Reliability and design notes

- Redis Streams consumer groups provide asynchronous delivery. Pending messages are reclaimed after 60 seconds.
- PostgreSQL `processed_events` prevents duplicate relational projections. MongoDB has a unique `event_id` index and the projector uses an upsert.
- The projector acknowledges and deletes a stream message only after processing succeeds; failures leave it pending for retry.
- Event timestamps must include a timezone and are normalized to UTC for PostgreSQL `TIMESTAMPTZ` storage.
- MongoDB stores the event history; PostgreSQL stores analytical score and model-metric projections.

## Repository map

| Path | Purpose |
| --- | --- |
| `scripts_r/` | Dataset extraction, cleaning/feature engineering, model training, and scoring |
| `services/gateway/` | Authenticated FastAPI event-ingress service |
| `services/projector/` | Redis consumer and MongoDB/PostgreSQL projection worker |
| `config/schema_events.json` | JSON Schema for pipeline events |
| `services/projector/ddl_relational.sql` | PostgreSQL serving schema and recent-score view |
| `docs/` | Architecture and event-flow documentation |
| `powerbi/` | Power BI data dictionary |
| `tests/` | Contract and stream acknowledgement tests |
| `data/` | Generated raw, processed, and serving artifacts |

## Operational limitations

The included Compose services are intentionally convenient for local development: PostgreSQL uses default credentials, and Redis and MongoDB have no authentication. Before production use, add managed secrets, authenticated and encrypted service connections, backups, monitoring/alerting, resource limits, and a documented retention policy. Review model quality, bias, privacy, and permitted use independently; the sample is not validated for consequential decisions.
