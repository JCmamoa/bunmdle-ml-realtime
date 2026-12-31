CREATE SCHEMA IF NOT EXISTS serving;

CREATE TABLE IF NOT EXISTS serving.processed_events (
  event_id VARCHAR(200) PRIMARY KEY,
  event_time TIMESTAMPTZ NOT NULL
);

CREATE TABLE IF NOT EXISTS serving.fact_scores (
  entity_id VARCHAR(200) NOT NULL,
  event_time TIMESTAMPTZ NOT NULL,
  model_version VARCHAR(50) NOT NULL,
  feature_version VARCHAR(50) NOT NULL,
  score DOUBLE PRECISION NOT NULL
);

DO $$
BEGIN
  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'serving'
      AND table_name = 'processed_events'
      AND column_name = 'event_time'
      AND data_type = 'timestamp without time zone'
  ) THEN
    ALTER TABLE serving.processed_events
      ALTER COLUMN event_time TYPE TIMESTAMPTZ
      USING event_time AT TIME ZONE 'UTC';
  END IF;

  IF EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'serving'
      AND table_name = 'fact_scores'
      AND column_name = 'event_time'
      AND data_type = 'timestamp without time zone'
  ) THEN
    ALTER TABLE serving.fact_scores
      ALTER COLUMN event_time TYPE TIMESTAMPTZ
      USING event_time AT TIME ZONE 'UTC';
  END IF;
END $$;

CREATE TABLE IF NOT EXISTS serving.fact_model_metrics (
  event_id VARCHAR(200) NOT NULL,
  entity_id VARCHAR(200) NOT NULL,
  event_time TIMESTAMPTZ NOT NULL,
  model_version VARCHAR(50) NOT NULL,
  feature_version VARCHAR(50) NOT NULL,
  model_name VARCHAR(200) NOT NULL,
  metric_name VARCHAR(100) NOT NULL,
  metric_value DOUBLE PRECISION NOT NULL,
  PRIMARY KEY (event_id, metric_name)
);

CREATE INDEX IF NOT EXISTS idx_fact_scores_time ON serving.fact_scores (event_time);
CREATE INDEX IF NOT EXISTS idx_fact_scores_entity ON serving.fact_scores (entity_id);
CREATE INDEX IF NOT EXISTS idx_fact_model_metrics_time
  ON serving.fact_model_metrics (event_time);

CREATE OR REPLACE VIEW serving.vw_scores_last_1h AS
SELECT
  date_trunc('minute', event_time) AS minute,
  AVG(score) AS avg_score,
  COUNT(*) AS cnt
FROM serving.fact_scores
WHERE event_time > (CURRENT_TIMESTAMP - INTERVAL '1 hour')
GROUP BY 1;
