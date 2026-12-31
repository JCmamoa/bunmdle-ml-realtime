library(tidyverse)
library(randomForest)
library(httr)
library(jsonlite)

emit_event <- function(entity_id, score) {
  evt <- list(
    event_id = paste0("scoring-", entity_id, "-", format(Sys.time(), "%Y%m%dT%H%M%OS6", tz = "UTC")),
    entity_id = entity_id,
    event_time = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    pipeline_stage = "scoring_output",
    model_version = Sys.getenv("MODEL_VERSION", "1.0.0"),
    feature_version = Sys.getenv("FEATURE_VERSION", "1.0.0"),
    batch_id = Sys.getenv("BATCH_ID", "initial"),
    data_quality = list(missing_rate = NA_real_, notes = ""),
    payload = list(score = score)
  )
  response <- POST(Sys.getenv("EVENT_GATEWAY_URL"),
                   add_headers(.headers = c(
                     Authorization = paste("Bearer", Sys.getenv("EVENT_API_KEY")),
                     "Content-Type" = "application/json"
                   )),
                   body = toJSON(evt, auto_unbox = TRUE, na = "null"), encode = "raw")
  stop_for_status(response)
}

model <- readRDS("data/serving/model_rf.rds")
df <- read_rds("data/processed/features.rds")

set.seed(1)
sampled <- df %>% slice_sample(n = 50)
scores <- predict(model, sampled, type = "prob")[, "1"]

for (i in seq_len(nrow(sampled))) {
  emit_event(paste0("row_", i), scores[i])
}
