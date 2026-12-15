# Image for Dagster USER CODE (code location server + run pods).
# Webserver and daemon run the official dagster image from the Helm chart, not this one.
#
#   docker build --platform linux/amd64 -t ghcr.io/klemens103/data-platform-lab:<tag> .

FROM python:3.12-slim

COPY --from=ghcr.io/astral-sh/uv:0.12.4 /uv /bin/uv

ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PROJECT_ENVIRONMENT=/app/.venv \
    PATH=/app/.venv/bin:$PATH \
    PYTHONUNBUFFERED=1

RUN useradd --create-home --uid 1000 dagster
WORKDIR /app

# 1. Dependencies only (cached layer as long as pyproject.toml/uv.lock don't change)
COPY pyproject.toml uv.lock .python-version ./
RUN uv sync --frozen --no-dev --no-install-project

# 2. Project code: Dagster definitions + dbt project
COPY dagster/ dagster/
COPY lakehouse/ lakehouse/
RUN uv sync --frozen --no-dev \
 && chown -R dagster:dagster /app

RUN mkdir -p /opt/dagster/dagster_home && chown -R dagster:dagster /opt/dagster
USER dagster

# 3. dbt manifest baked into the image (production has no `dagster dev` -> no prepare_if_dev)
RUN cd lakehouse && dbt parse --quiet && test -f target/manifest.json

# 4. DuckDB extensions pre-installed, so pods don't download them at runtime
RUN python -c "import duckdb; duckdb.sql('INSTALL azure; INSTALL httpfs')"

# Default for `docker run`; in Kubernetes the Helm chart sets the command itself.
EXPOSE 3030
CMD ["dagster", "api", "grpc", "-m", "orchestration.definitions", "-h", "0.0.0.0", "-p", "3030"]
