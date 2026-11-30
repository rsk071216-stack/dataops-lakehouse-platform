# Pipeline image: the exact code CI tested, run by the Azure Container Apps Job.
# Base images are pinned by digest; Dependabot (docker ecosystem) proposes bumps.

FROM ghcr.io/astral-sh/uv:0.13.10@sha256:a3ea1357342c1a4bf9a0c53a3deb1b55379aefa037338d8113d5771efa01774f AS uv

FROM python:3.12.15-slim-trixie@sha256:a0f57064cbdcd6285fa45f51237ab0b35ea8ebaed06a1f5973e89e19dfb86704 AS build
COPY --from=uv /uv /uvx /bin/
ENV UV_COMPILE_BYTECODE=1 \
    UV_LINK_MODE=copy \
    UV_PYTHON_DOWNLOADS=never \
    UV_PROJECT_ENVIRONMENT=/opt/venv
WORKDIR /app

# Dependencies first (cached layer), strictly from the committed lockfile.
COPY pyproject.toml uv.lock README.md ./
RUN uv sync --frozen --no-dev --no-install-project

COPY src ./src
COPY transform ./transform
COPY contracts ./contracts
COPY data ./data
RUN uv sync --frozen --no-dev

# Bake dbt packages and the manifest into the image (dagster-dbt loads it at start).
WORKDIR /app/transform
RUN DBT_PROFILES_DIR=. DBT_TARGET=postgres /opt/venv/bin/dbt deps \
 && DBT_PROFILES_DIR=. DBT_TARGET=postgres /opt/venv/bin/dbt parse \
 && rm -rf logs

FROM python:3.12.15-slim-trixie@sha256:a0f57064cbdcd6285fa45f51237ab0b35ea8ebaed06a1f5973e89e19dfb86704 AS runtime
LABEL org.opencontainers.image.title="dataops-lakehouse-platform" \
      org.opencontainers.image.description="dlt + dbt + Dagster lakehouse pipeline with Write-Audit-Publish" \
      org.opencontainers.image.licenses="MIT"

RUN groupadd --system --gid 10001 lakehouse \
 && useradd --system --uid 10001 --gid lakehouse --home-dir /app --no-create-home \
      --shell /usr/sbin/nologin lakehouse

COPY --from=build --chown=10001:10001 /opt/venv /opt/venv
COPY --from=build --chown=10001:10001 /app /app

ENV PATH=/opt/venv/bin:$PATH \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    DAGSTER_HOME=/tmp/dagster \
    LAKEHOUSE_DLT_DIR=/tmp/dlt \
    DBT_SEND_ANONYMOUS_USAGE_STATS=false \
    DO_NOT_TRACK=1

USER 10001:10001
WORKDIR /app
# A batch job has no port to probe; Container Apps tracks the process exit code.
HEALTHCHECK NONE
ENTRYPOINT ["lakehouse"]
CMD ["run"]
