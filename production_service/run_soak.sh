#!/usr/bin/env bash
# Build and soak-test the Nomancry Real-World Production Service Template.
#
# Usage:
#   # Quick smoke soak (15s, in-memory mode, --os-sandbox-strict):
#   examples/production_service/run_soak.sh --duration 15
#
#   # Full 24h soak against PostgreSQL 16 (after `docker compose up -d`):
#   PGHOST=127.0.0.1 PGPORT=5432 PGUSER=nc PGDATABASE=prod_service PGPASSWORD=nc_dev_password \
#     examples/production_service/run_soak.sh --duration 86400 --sample-interval 60 \
#     --report-csv soak_24h.csv --report-json soak_24h.json
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
SRC="$HERE/server.nc"

NC="${NC:-}"
if [ -z "$NC" ]; then
  if [ -x "$ROOT/target/release/nc" ]; then
    NC="$ROOT/target/release/nc"
  elif command -v nc >/dev/null 2>&1; then
    NC="$(command -v nc)"
  else
    (cd "$ROOT" && cargo build --release --bin nc)
    NC="$ROOT/target/release/nc"
  fi
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/nc_prod_soak.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

echo "== [1/4] Static check (capabilities, taint, types, macros)"
"$NC" check "$SRC"

echo "== [2/4] Unit tests (derive Default/Ord/Eq/Hash/Json + contracts)"
"$NC" test "$SRC"

echo "== [3/4] Contract fuzzing"
"$NC" fuzz "$SRC"

BIN="$WORK/prod_service"
SANDBOX_FLAG="${SANDBOX_FLAG:---os-sandbox-strict}"

echo "== [4/4] Build release binary ($SANDBOX_FLAG) and run soak harness"
"$NC" build --release "$SANDBOX_FLAG" "$SRC" -o "$BIN"

python3 "$HERE/soak.py" --binary "$BIN" "$@"
