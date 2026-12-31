# Architecture Diagram

This document summarizes the deployed components in the local bundle and how an ML event moves from the R pipeline to Power BI. The architecture is asynchronous after the gateway accepts an event.

## Application Architecture

<!-- mermaid-checked: no \n, no em-dash/en-dash, no {} in labels, subgraphs are id["label"], arrows are -->|"label"|, all subgraphs closed by end, ids unique -->
```mermaid
flowchart TD
    subgraph Source["Data Source"]
        UCI["UCI Adult dataset"]
    end
    subgraph Pipeline["ML Pipeline - R"]
        Extract["Extract and clean"]
        Features["Feature engineering"]
        Train["Train and evaluate"]
        Score["Score sample rows"]
    end
    subgraph Ingress["Event Ingress"]
        Gateway["FastAPI gateway"]
        Stream[("Redis Stream")]
    end
    subgraph Projection["Asynchronous Projection"]
        Worker["Projector worker"]
        Audit[("MongoDB events")]
        Serving[("PostgreSQL serving")]
    end
    subgraph Consumer["Analytics"]
        PowerBI["Power BI"]
    end

    UCI -->|"download CSV"| Extract
    Extract -->|"prepared rows"| Features
    Features -->|"encoded features"| Train
    Train -->|"saved model"| Score
    Extract -->|"pipeline events"| Gateway
    Features -->|"pipeline events"| Gateway
    Train -->|"AUC event"| Gateway
    Score -->|"score events"| Gateway
    Gateway -->|"authenticated enqueue"| Stream
    Stream -->|"consumer group"| Worker
    Worker -->|"event upsert"| Audit
    Worker -->|"score and metric rows"| Serving
    Serving -->|"database connector"| PowerBI
```

### Technology Stack Summary

| Layer | Technology | Version | Purpose |
| --- | --- | --- | --- |
| Data and ML pipeline | R, tidyverse, caret, randomForest, pROC | Package versions are not pinned | Download, transform, train, evaluate, and score the sample data. |
| Event API | FastAPI, Uvicorn, Pydantic | 0.110.0, 0.29.0, 2.10.6 | Validate events and enforce bearer-key authentication. |
| Event transport | Redis Streams | Redis 7 image | Buffer events and provide consumer-group delivery. |
| Projection worker | Python, redis-py, Motor, asyncpg, tenacity | redis-py 5.0.3, Motor 3.7.1, asyncpg 0.30.0, tenacity 9.0.0 | Consume, retry, and project events. Python runtime version is not pinned. |
| Event store | MongoDB | MongoDB 7 image | Preserve event documents for audit and replay. |
| Analytics store | PostgreSQL | PostgreSQL 16 image | Store score and model-metric facts for analysis. |
| Reporting | Power BI | Not pinned in this repository | Connect to PostgreSQL serving tables and view. |

### Data Storage & External Services

Redis Streams decouples event acceptance from downstream processing. MongoDB retains each event document, while PostgreSQL receives idempotent relational projections for `scoring_output` and `model_metrics` events. Power BI reads the PostgreSQL schema. The R extraction step downloads the UCI Adult dataset over HTTPS; the dataset is not provided as an external runtime service.

### Key Architectural Decisions

- Separates synchronous event validation/enqueue from asynchronous storage and analytics projection.
- Uses event IDs, MongoDB upserts, and PostgreSQL `processed_events` to make retries idempotent across the stores.
- Uses timezone-aware timestamps and PostgreSQL `TIMESTAMPTZ` to preserve event-time semantics.

## Component Relationships

<!-- mermaid-checked: no \n, no em-dash/en-dash, no {} in labels, subgraphs are id["label"], arrows are -->|"label"|, all subgraphs closed by end, ids unique -->
```mermaid
flowchart LR
    subgraph RLayer["R Pipeline"]
        cExtract["01 extraction"]
        cClean["02 cleaning and features"]
        cTrain["03 training and evaluation"]
        cScore["04 scoring"]
    end
    subgraph ApiLayer["Event Ingress"]
        cEvent["Pydantic event contract"]
        cAuth["Bearer key check"]
        cGateway["FastAPI routes"]
    end
    subgraph QueueLayer["Queue and Projection"]
        cStream[("Redis stream group")]
        cProcess["Projector event handler"]
        cRetry["Retry and pending reclaim"]
    end
    subgraph StoreLayer["Persistence"]
        cMongo[("MongoDB events")]
        cSQL[("PostgreSQL serving")]
    end

    cExtract -->|"creates raw event"| cGateway
    cClean -->|"creates stage events"| cGateway
    cTrain -->|"creates metric event"| cGateway
    cScore -->|"creates score events"| cGateway
    cGateway -->|"validates payload"| cEvent
    cEvent -->|"authenticated request"| cAuth
    cAuth -->|"appends payload"| cStream
    cStream -->|"delivers message"| cProcess
    cProcess -->|"writes event upsert"| cMongo
    cProcess -->|"writes analytical projection"| cSQL
    cProcess -.->|"retries failures"| cRetry
    cRetry -.->|"reclaims pending message"| cStream
```

### Component Inventory

| Component | Layer | Type | Responsibility |
| --- | --- | --- | --- |
| `01_extraction.R` | R Pipeline | Producer script | Downloads the sample dataset and emits `raw_ingested`. |
| `02_clean_features.R` | R Pipeline | Producer script | Cleans and encodes data; emits `cleaned_ready` and `features_ready`. |
| `03_train_eval.R` | R Pipeline | Producer script | Trains the Random Forest, calculates AUC, and emits `model_metrics`. |
| `04_scoring_stream.R` | R Pipeline | Producer script | Scores 50 sampled rows and emits `scoring_output`. |
| Event model | Event Ingress | Pydantic schema | Enforces required fields, stage values, and timezone-aware event time. |
| API key check | Event Ingress | Authentication check | Rejects requests without the configured bearer key. |
| Gateway routes | Event Ingress | FastAPI endpoints | Exposes `/health` and `POST /events`. |
| Redis consumer group | Queue and Projection | Message broker | Buffers events and tracks delivery/pending messages. |
| Projector handler | Queue and Projection | Async worker | Applies event data to MongoDB and the relevant PostgreSQL fact table. |
| Retry and pending reclaim | Queue and Projection | Reliability mechanism | Retries transient processing failures and reclaims messages idle for 60 seconds. |
| MongoDB `events` | Persistence | Document collection | Keeps one event document per event ID for audit and replay. |
| PostgreSQL `serving` | Persistence | Relational schema | Stores idempotency records, scores, model metrics, and the recent-score view. |
