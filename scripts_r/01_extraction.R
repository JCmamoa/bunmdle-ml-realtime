library(tidyverse)
library(httr)
library(jsonlite)

emit_event <- function(stage, entity_id, payload, dq = list(missing_rate = NA_real_, notes = "")) {
  evt <- list(
    event_id = paste0(stage, "-", entity_id, "-", format(Sys.time(), "%Y%m%dT%H%M%OS6", tz = "UTC")),
    entity_id = entity_id,
    event_time = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    pipeline_stage = stage,
    model_version = Sys.getenv("MODEL_VERSION", "1.0.0"),
    feature_version = Sys.getenv("FEATURE_VERSION", "1.0.0"),
    batch_id = Sys.getenv("BATCH_ID", "initial"),
    data_quality = dq,
    payload = payload
  )
  response <- POST(Sys.getenv("EVENT_GATEWAY_URL"),
                   add_headers(.headers = c(
                     Authorization = paste("Bearer", Sys.getenv("EVENT_API_KEY")),
                     "Content-Type" = "application/json"
                   )),
                   body = toJSON(evt, auto_unbox = TRUE, na = "null"), encode = "raw")
  stop_for_status(response)
}

dir.create("data/raw", recursive = TRUE, showWarnings = FALSE)
url <- "https://archive.ics.uci.edu/ml/machine-learning-databases/adult/adult.data"
raw <- read_csv(url, col_names = FALSE, show_col_types = FALSE)
write_csv(raw, "data/raw/adult_raw.csv")

emit_event("raw_ingested", "dataset_adult", list(rows = nrow(raw), cols = ncol(raw)))
