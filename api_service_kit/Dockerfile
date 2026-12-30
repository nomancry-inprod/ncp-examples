# syntax=docker/dockerfile:1

# Stage 1: build the Nomancry service binary
FROM rust:1.85-slim-bookworm AS builder

RUN apt-get update && apt-get install -y --no-install-recommends \
    gcc \
    libc6-dev \
    && rm -rf /var/lib/apt/lists/*

# Assumes `nc` compiler binary is installed or copied into /usr/local/bin/nc
# Replace with your release download or source build step as needed.
COPY --from=ghcr.io/nomancry-inprod/nc:v0.0.41 /usr/local/bin/nc /usr/local/bin/nc

# Build context is the repository root so the path dependencies under
# packages/ resolve from examples/api_service_kit/nc.toml.
WORKDIR /src
COPY packages ./packages
COPY examples/api_service_kit ./examples/api_service_kit

RUN nc check --manifest examples/api_service_kit/nc.toml \
    && nc build --manifest examples/api_service_kit/nc.toml -o /app/api_service

# Stage 2: minimal runtime image
FROM debian:bookworm-slim AS runtime

RUN apt-get update && apt-get install -y --no-install-recommends \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --system --uid 10001 --no-create-home appuser

WORKDIR /app
COPY --from=builder /app/api_service /app/api_service

USER appuser
EXPOSE 8080

HEALTHCHECK --interval=30s --timeout=3s --start-period=5s --retries=3 \
    CMD ["/bin/sh", "-c", "exec 3<>/dev/tcp/127.0.0.1/8080 || exit 1"]

ENTRYPOINT ["/app/api_service"]
