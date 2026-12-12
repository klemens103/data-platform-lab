# Lakehouse pipeline: ingestion -> bronze, dbt -> silver -> gold.
#
#   make all                 # whole pipeline for MONTH (default 2024-01)
#   make all MONTH=2024-02
#   make ingest | silver | gold

MONTH ?= 2024-01
DBT   := cd lakehouse && uv run dbt
# Run a test only once ALL models it reads are built or upstream of the selection
# (e.g. the gold-vs-silver test runs with gold, not already with silver).
SEL   := --indirect-selection buildable

.PHONY: all ingest silver gold

all: ingest silver gold

# raw NYC taxi data -> bronze/ (Python + DuckDB)
ingest:
	uv run python scripts/ingest_bronze.py $(MONTH)

# bronze -> silver: clean, type, filter (dbt models + tests)
silver:
	$(DBT) build --select path:models/silver $(SEL)

# silver -> gold: aggregates (dbt models + tests)
gold:
	$(DBT) build --select path:models/gold $(SEL)
