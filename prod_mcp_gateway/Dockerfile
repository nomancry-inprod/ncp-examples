# Multi-stage production Dockerfile for prod_mcp_gateway (Nomancry MCP Firewall / API Gateway)
#
# Stage 1: Build the zero-dependency Pure Rust `nc` compiler and compile
#          examples/prod_mcp_gateway to a native hardened ISO C99 binary.
# Stage 2: Minimal non-root Debian slim runtime image with read-only friendly layout.

FROM rust:1.83-slim-bookworm AS builder

RUN apt-get update && apt-get install -y --no-install-recommends \
        build-essential \
        ca-certificates \
        libsqlite3-dev \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
COPY . .

# Build the Nomancry compiler
RUN cargo build --release --locked

# Generate lockfile and build the production gateway binary
WORKDIR /src/examples/prod_mcp_gateway
RUN /src/target/release/nc lock --manifest nc.toml \
    && /src/target/release/nc build --manifest nc.toml --hardened -o /out/prod_mcp_gateway

FROM debian:bookworm-slim AS runtime

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates \
        libsqlite3-0 \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --system --gid 10001 nc \
    && useradd --system --uid 10001 --gid nc --home /var/lib/nc-gateway --shell /usr/sbin/nologin nc \
    && mkdir -p /var/lib/nc-gateway \
    && chown -R nc:nc /var/lib/nc-gateway

COPY --from=builder /out/prod_mcp_gateway /usr/local/bin/prod_mcp_gateway

USER 10001:10001
WORKDIR /var/lib/nc-gateway

ENV GATEWAY_HOST=0.0.0.0 \
    GATEWAY_PORT=18090 \
    GATEWAY_RATE_CAPACITY=100 \
    GATEWAY_RATE_REFILL_PER_SEC=20 \
    GATEWAY_AUDIT_PATH=/var/lib/nc-gateway/audit.jsonl \
    GATEWAY_JWT_ISS=https://auth.benthica.local \
    GATEWAY_JWT_AUD=nc-mcp-gateway \
    GATEWAY_LOG_LEVEL=info

EXPOSE 18090

# Matches signal_trap_int() in src/main.nc for graceful drain + shutdown.
STOPSIGNAL SIGINT

HEALTHCHECK --interval=15s --timeout=3s --start-period=5s --retries=3 \
    CMD ["sh", "-c", "exec 3<>/dev/tcp/127.0.0.1/${GATEWAY_PORT:-18090} && printf 'GET /healthz HTTP/1.1\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n' >&3 && grep -q '200 OK' <&3"]

ENTRYPOINT ["/usr/local/bin/prod_mcp_gateway"]
