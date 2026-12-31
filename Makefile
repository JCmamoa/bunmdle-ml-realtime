SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.ONESHELL:

ENV_FILE ?= .env
VENV ?= .venv
PYTHON := $(VENV)/bin/python
PIP := $(VENV)/bin/pip
RSCRIPT ?= Rscript
GATEWAY_PORT ?= 8001

ifneq (,$(wildcard $(ENV_FILE)))
include $(ENV_FILE)
export $(shell sed -n 's/^[[:space:]]*\([A-Za-z_][A-Za-z0-9_]*\)=.*/\1/p' $(ENV_FILE))
endif

.PHONY: help env infra down db-init venv r-deps install-gateway install-projector \
        install-all gateway projector services r-extract r-clean r-train r-score \
        r-pipeline smoke test compile

help:
	@echo "Targets:"
	@echo "  make env              Create .env from .env.example if missing"
	@echo "  make infra            Start Redis, Postgres, and MongoDB"
	@echo "  make down             Stop containers (keeps named data volumes)"
	@echo "  make db-init          Apply the relational DDL"
	@echo "  make venv             Create .venv and install Python dependencies"
	@echo "  make r-deps           Install the R packages used by the pipeline"
	@echo "  make gateway          Run the FastAPI gateway"
	@echo "  make projector        Run the asynchronous Redis Streams projector"
	@echo "  make services         Run gateway and projector; Ctrl+C stops both"
	@echo "  make r-pipeline       Run extraction, cleaning, training, and scoring"
	@echo "  make smoke            POST a sample event; requires EVENT_API_KEY"
	@echo "  make test             Run the Python contract tests"
	@echo "  make compile          Compile Python and check R script syntax"

env:
	if [[ ! -f "$(ENV_FILE)" ]]; then
		cp .env.example "$(ENV_FILE)"
		echo "Created $(ENV_FILE); set EVENT_API_KEY before starting services."
	fi

infra:
	docker compose up -d --wait

down:
	docker compose down

db-init:
	test -n "$${SQL_DSN:-}" || { echo "SQL_DSN is not set in $(ENV_FILE)" >&2; exit 1; }
	test "$${SQL_SCHEMA:-serving}" = "serving" || { echo "The bundled DDL supports SQL_SCHEMA=serving only" >&2; exit 1; }
	psql "$$SQL_DSN" -v ON_ERROR_STOP=1 -f services/projector/ddl_relational.sql

venv:
	python3 -m venv "$(VENV)"
	"$(PIP)" install --upgrade pip
	"$(PIP)" install -r services/gateway/requirements.txt -r services/projector/requirements.txt

r-deps:
	"$(RSCRIPT)" -e 'packages <- c("tidyverse", "httr", "jsonlite", "caret", "randomForest", "pROC"); missing <- packages[!vapply(packages, requireNamespace, logical(1), quietly = TRUE)]; if (length(missing)) install.packages(missing, repos = "https://cloud.r-project.org")'

install-gateway:
	"$(PIP)" install -r services/gateway/requirements.txt

install-projector:
	"$(PIP)" install -r services/projector/requirements.txt

install-all: install-gateway install-projector

gateway:
	test -n "$${EVENT_API_KEY:-}" && test "$$EVENT_API_KEY" != "REPLACE_ME" || { echo "Set EVENT_API_KEY in $(ENV_FILE)" >&2; exit 1; }
	PYTHONPATH=services/gateway "$(PYTHON)" -m uvicorn main:app --app-dir services/gateway --host 0.0.0.0 --port "$(GATEWAY_PORT)" --reload

projector:
	test -n "$${SQL_DSN:-}" || { echo "SQL_DSN is not set in $(ENV_FILE)" >&2; exit 1; }
	PYTHONPATH=services/projector "$(PYTHON)" services/projector/main.py

services:
	test -n "$${EVENT_API_KEY:-}" && test "$$EVENT_API_KEY" != "REPLACE_ME" || { echo "Set EVENT_API_KEY in $(ENV_FILE)" >&2; exit 1; }
	test -n "$${SQL_DSN:-}" || { echo "SQL_DSN is not set in $(ENV_FILE)" >&2; exit 1; }
	gateway_pid=
	projector_pid=
	cleanup() {
		if [[ -n "$$gateway_pid" ]]; then kill "$$gateway_pid" 2>/dev/null || true; fi
		if [[ -n "$$projector_pid" ]]; then kill "$$projector_pid" 2>/dev/null || true; fi
		if [[ -n "$$gateway_pid" ]]; then wait "$$gateway_pid" 2>/dev/null || true; fi
		if [[ -n "$$projector_pid" ]]; then wait "$$projector_pid" 2>/dev/null || true; fi
	}
	trap cleanup EXIT INT TERM
	PYTHONPATH=services/gateway "$(PYTHON)" -m uvicorn main:app --app-dir services/gateway --host 0.0.0.0 --port "$(GATEWAY_PORT)" &
	gateway_pid=$$!
	PYTHONPATH=services/projector "$(PYTHON)" services/projector/main.py &
	projector_pid=$$!
	wait -n "$$gateway_pid" "$$projector_pid"
	echo "A service stopped unexpectedly." >&2
	exit 1

r-extract:
	"$(RSCRIPT)" scripts_r/01_extraction.R

r-clean:
	"$(RSCRIPT)" scripts_r/02_clean_features.R

r-train:
	"$(RSCRIPT)" scripts_r/03_train_eval.R

r-score:
	"$(RSCRIPT)" scripts_r/04_scoring_stream.R

r-pipeline:
	$(MAKE) r-extract
	$(MAKE) r-clean
	$(MAKE) r-train
	$(MAKE) r-score

smoke:
	test -n "$${EVENT_API_KEY:-}" && test "$$EVENT_API_KEY" != "REPLACE_ME" || { echo "Set EVENT_API_KEY in $(ENV_FILE)" >&2; exit 1; }
	event_id="smoke-$$(date +%s%N)"
	event_time="$$(date -u +%Y-%m-%dT%H:%M:%SZ)"
	payload=$$(printf '{"event_id":"%s","entity_id":"smoke","event_time":"%s","pipeline_stage":"raw_ingested","model_version":"1.0.0","feature_version":"1.0.0","batch_id":"smoke","data_quality":{"missing_rate":0,"notes":"ok"},"payload":{}}' "$$event_id" "$$event_time")
	code=$$(curl -sS -o /dev/null -w "%{http_code}" -X POST http://localhost:"$(GATEWAY_PORT)"/events \
		-H "Content-Type: application/json" \
		-H "Authorization: Bearer $${EVENT_API_KEY}" \
		-d "$$payload")
	echo "HTTP $$code"
	test "$$code" -eq 202

test:
	"$(PYTHON)" -m unittest discover -s tests -v

compile:
	@echo "Compiling Python source..."
	"$(PYTHON)" -m compileall -q services tests
	@echo "Checking R script syntax..."
	"$(RSCRIPT)" --vanilla -e 'files <- list.files("scripts_r", pattern="\\.R$$", full.names=TRUE); for (f in files) { parse(file=f); cat("PASS:", f, "\n") }'
	@echo "Compilation and syntax checks passed."
