library(tidyverse)
library(caret)
library(randomForest)
library(pROC)
library(httr)
library(jsonlite)

emit_event <- function(stage, payload) {
  evt <- list(
    event_id = paste0(stage, "-", format(Sys.time(), "%Y%m%dT%H%M%OS6", tz = "UTC")),
    entity_id = "dataset_adult",
    event_time = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC"),
    pipeline_stage = stage,
    model_version = Sys.getenv("MODEL_VERSION", "1.0.0"),
    feature_version = Sys.getenv("FEATURE_VERSION", "1.0.0"),
    batch_id = Sys.getenv("BATCH_ID", "initial"),
    data_quality = list(missing_rate = NA_real_, notes = ""),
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

dir.create("data/serving", recursive = TRUE, showWarnings = FALSE)
df <- read_rds("data/processed/features.rds")
set.seed(42)
idx <- createDataPartition(df$income_bin, p = 0.7, list = FALSE)
train <- df[idx, ]
test <- df[-idx, ]

train$income_bin <- as.factor(train$income_bin)
test$income_bin <- as.factor(test$income_bin)

rf <- randomForest(income_bin ~ ., data = train, ntree = 200)
prob <- predict(rf, test, type = "prob")[, "1"]
auc_val <- as.numeric(auc(roc(as.numeric(as.character(test$income_bin)), prob)))

saveRDS(rf, file = "data/serving/model_rf.rds")
write_csv(tibble(metric = "AUC", value = auc_val), "data/serving/model_metrics.csv")

emit_event("model_metrics", list(model = "randomForest", auc = auc_val))
