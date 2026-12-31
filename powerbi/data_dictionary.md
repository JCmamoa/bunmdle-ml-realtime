# Data Dictionary

- entity_id: business key for the scored entity.
- event_time: UTC timestamp of the event.
- model_version, feature_version: versioning for reproducibility.
- score: predicted probability from the model.
- `serving.fact_model_metrics`: one row per model metric, including AUC.
- vw_scores_last_1h: minute-level aggregates for near real-time visuals.
