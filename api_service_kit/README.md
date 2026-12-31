# Nomancry API Service Kit

A multi-package reference backend starter written in **Nomancry v0.0.44** that composes five
workspace packages instead of bundling their code into one file:

- `GET /health`: `200 OK` JSON health check
- `GET /metrics`, Prometheus text exposition (`http_requests_total`)
- `GET /openapi.json`: OpenAPI 3.1 JSON specification
- `GET /v1/items` & `GET /v1/items/:id`, Bearer token auth (`ct_eq` constant-time compare), overflow-safe fixed-window rate limiting (`429`), path-traversal guard (`400`), JSON escaping, and structured JSON log output
- Pure request dispatcher `handle_request(raw_req, state, now_ms) -> DispatchResult`
- Least-privilege capabilities: `uses [Net.Listen]` on `serve_once`, `uses [IO]` only on `main`

## Composed Packages

Directly imported (5 packages, resolved through `nc.toml` + `nc.lock`):

| Package | Used for |
|---------|----------|
| `http_router` | request parsing (`parse_request`), response encoding (`encode_response_with_headers`), security headers (`security_headers`) |
| `http_guard` | Bearer-token extraction (`extract_bearer_token`), constant-time token compare (`token_matches`), fixed-window limiter (`RateWindow`, `rate_window_new`, `rate_window_allow`) |
| `obs_log` | structured JSON request logs (`log_http_request`) and Prometheus helpers (`prom_label`, `prom_help_type`, `prom_counter_line`) |
| `openapi` | OpenAPI 3.1 JSON escaping (`openapi_escape_json`) |
| `env_config` | startup configuration validation (`validate_config`) |

The merged capability policy in `nc.toml` allows `IO`, `Net.Listen`, and
`Deception.Tarpit` (the last is required only because `http_router` exports tarpit helpers).

## Files

| File | Purpose |
|------|---------|
| `service.nc` | API service + pure dispatcher + `serve_once` listener, importing the packages above |
| `test_service.nc` | Unit/smoke tests covering 200, 400, 401, 404, 429, `/metrics`, `/openapi.json`, and `env_config` wiring |
| `nc.toml` | Package manifest with the five path dependencies and capability policy |
| `nc.lock` | Verified dependency lockfile (regenerate with `nc lock --manifest nc.toml`) |
| `Dockerfile` | Multi-stage build using `nc` compiler + non-root `debian:bookworm-slim` runtime |
| `Caddyfile` | Automatic-TLS reverse proxy forwarding to `127.0.0.1:8080` |

## Run, Test, and Audit

Using the `nc` CLI (adjust path if `nc` is in `$PATH`):

```bash
NC=/tmp/nc_320/target/release/nc

# Type-check & capability-check (manifest resolves the package imports)
$NC check --manifest examples/api_service_kit/nc.toml
$NC check --manifest examples/api_service_kit/nc.toml examples/api_service_kit/test_service.nc

# Security / capability audit
$NC audit --manifest examples/api_service_kit/nc.toml

# Run smoke tests
$NC test --manifest examples/api_service_kit/nc.toml examples/api_service_kit/test_service.nc

# Run startup self-check (prints structured JSON logs)
$NC run --manifest examples/api_service_kit/nc.toml
```

> **Note on binding a live socket:** `serve_once` declares `uses [Net.Listen]`. To drive a live loop from `main`, call `serve_once(8080, 5000, state, now_ms)` inside `main` and add `Net.Listen` to `main`'s `uses [...]` clause.

## Docker & Caddy Quickstart

The Docker build context is the repository root so the path dependencies remain resolvable:

```yaml
# docker-compose.yml (example)
services:
  api:
    build:
      context: .
      dockerfile: examples/api_service_kit/Dockerfile
    expose:
      - "8080"
    restart: unless-stopped

  caddy:
    image: caddy:2-alpine
    ports:
      - "80:80"
      - "443:443"
    volumes:
      - ./Caddyfile:/etc/caddy/Caddyfile:ro
      - caddy_data:/data
      - caddy_config:/config
    depends_on:
      - api
    restart: unless-stopped

volumes:
  caddy_data:
  caddy_config:
```

When running Caddy inside Docker Compose, update `reverse_proxy 127.0.0.1:8080` in `Caddyfile` to `reverse_proxy api:8080`.
