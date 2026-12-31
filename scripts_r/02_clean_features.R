library(tidyverse)
library(caret)
library(httr)
library(jsonlite)

emit_event <- function(stage, payload, dq = list(missing_rate = NA_real_, notes = "")) {
  evt <- list(
    event_id = paste0(stage, "-", format(Sys.time(), "%Y%m%dT%H%M%OS6", tz = "UTC")),
    entity_id = "dataset_adult",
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

dir.create("data/processed", recursive = TRUE, showWarnings = FALSE)
df <- read_csv("data/raw/adult_raw.csv", col_names = FALSE, show_col_types = FALSE)
names(df) <- c("age","workclass","fnlwgt","education","education_num","marital_status",
               "occupation","relationship","race","sex","capital_gain","capital_loss",
               "hours_per_week","native_country","income")

df <- df %>% mutate(across(where(is.character), ~ str_trim(.x)))
miss_rate <- mean(unlist(lapply(df, function(column) {
  if (is.character(column)) column == "?" else is.na(column)
})))
df <- df %>%
  mutate(across(where(is.character), ~ replace_na(na_if(.x, "?"), "Unknown"))) %>%
  distinct()
write_csv(df, "data/processed/cleaned.csv")
emit_event("cleaned_ready", list(rows = nrow(df)), list(missing_rate = miss_rate, notes = "Trimmed text; removed duplicates"))

df2 <- df %>% mutate(income_bin = if_else(income == ">50K", 1L, 0L))
dummies <- dummyVars(~ workclass + education + marital_status + occupation + relationship + race + sex + native_country,
                     data = df2)
encoded <- as_tibble(predict(dummies, df2))
names(encoded) <- make.names(names(encoded), unique = TRUE)
features <- bind_cols(df2 %>% select(age, education_num, hours_per_week, capital_gain, capital_loss, fnlwgt, income_bin),
                      encoded)

write_rds(features, "data/processed/features.rds")
emit_event("features_ready", list(rows = nrow(features), cols = ncol(features)))
