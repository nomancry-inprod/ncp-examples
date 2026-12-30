#!/usr/bin/env bash
# Starts a private Postgres 16, starts one Notes API implementation, runs the
# conformance test and the load test, and stops everything it started.
#
#   run.sh go | rust | nc
#   run.sh cmd PROGRAM [ARGS...]     any server that follows SPEC.md "Process contract"
#
# Settings (environment): PGBIN, SKIP_LOAD=1, LOAD_CONNS (32), LOAD_WARMUP (3),
# LOAD_SECONDS (10, warm-up plus this at most 20), DB_POOL_SIZE (16),
# ARGON2_MEMORY_KIB (19456), ARGON2_PASSES (2), KEEP_LOGS=DIR,
# CHECK_DB_RECOVERY=1 (restart only the private Postgres started by this script).
# Run it as a normal user, or as root: Postgres then runs as `postgres` or `nobody`.
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/../.." && pwd)
PGBIN=${PGBIN:-/usr/lib/postgresql/16/bin}
IMPL=${1:?usage: run.sh go|rust|nc|cmd PROGRAM...}
shift

[ -x "$PGBIN/initdb" ] || { echo "no Postgres in $PGBIN (set PGBIN)" >&2; exit 2; }

WORK=$(mktemp -d)
SERVER_PID=""
STUB_PID=""
PG_STARTED=""

if [ "$(id -u)" = 0 ]; then
    PGOS=$(id -u postgres >/dev/null 2>&1 && echo postgres || echo nobody)
    as_pg() { (cd "$WORK" && HOME="$WORK/pg" runuser -u "$PGOS" -- "$@"); }
else
    PGOS=""
    as_pg() { "$@"; }
fi

stop_server() {
    if [ -n "$SERVER_PID" ]; then
        kill "$SERVER_PID" 2>/dev/null || true
        wait "$SERVER_PID" 2>/dev/null || true
        SERVER_PID=""
    fi
}

cleanup() {
    status=$?
    stop_server
    if [ -n "$STUB_PID" ]; then kill "$STUB_PID" 2>/dev/null || true; fi
    if [ -n "$PG_STARTED" ]; then
        as_pg "$PGBIN/pg_ctl" -D "$WORK/pg/data" -m immediate -w stop >/dev/null 2>&1 || true
    fi
    if [ -n "${KEEP_LOGS:-}" ]; then
        mkdir -p "$KEEP_LOGS" && cp "$WORK"/*.log "$WORK"/pg/*.log "$KEEP_LOGS"/ 2>/dev/null || true
    fi
    if [ "$status" != 0 ] && [ -s "$WORK/server.log" ]; then
        echo "--- last lines of the server log ---" >&2
        tail -20 "$WORK/server.log" >&2
    fi
    rm -rf "$WORK"
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

free_port() {
    python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'
}

CONFORMANCE_FLAGS=()

# ---- build the server before anything is started
case "$IMPL" in
    go)
        GO=$(command -v go || echo /usr/local/go/bin/go)
        (cd "$ROOT/bench/backend_api/go" && GOFLAGS=-p=1 "$GO" build -o "$WORK/server" .)
        SERVER=("$WORK/server") ;;
    rust)
        RUST_TARGET=${RUST_BASELINE_TARGET:-$ROOT/target/backend_api_rust}
        CARGO_TARGET_DIR="$RUST_TARGET" cargo build --release --locked -j1 \
            --manifest-path "$ROOT/bench/backend_api/rust/Cargo.toml"
        SERVER=("$RUST_TARGET/release/notes-api-baseline") ;;
    nc|nc)
        SRC="$HERE/server.nc"
        [ -f "$SRC" ] || { echo "$SRC does not exist yet" >&2; exit 2; }
        if [ -z "${NC:-}" ]; then
            (cd "$ROOT" && cargo build --release -j1)
            NC=$ROOT/target/release/nc
        fi
        "$NC" build --release "$SRC" -o "$WORK/server"
        CONFORMANCE_FLAGS+=(--notes-idempotency)
        SERVER=("$WORK/server") ;;
    cmd)
        [ "$#" -gt 0 ] || { echo "run.sh cmd needs a program" >&2; exit 2; }
        SERVER=("$@") ;;
    *) echo "unknown implementation: $IMPL" >&2; exit 2 ;;
esac
if [ "${SKIP_LOAD:-}" != 1 ]; then
    LOADGEN="$WORK/loadgen"
    "${CC:-cc}" -std=c99 -O2 -Wall -Wextra -Werror -pthread "$HERE/loadgen.c" -o "$LOADGEN"
fi

# ---- private Postgres
# The password exists only in this process, its children and, for a moment, a
# mode 600 file. It never appears on a command line.
PASSWORD=$(od -An -N24 -tx1 /dev/urandom | tr -d ' \n')
chmod 755 "$WORK"
mkdir -m 700 "$WORK/pg"
(umask 077; printf '%s\n' "$PASSWORD" > "$WORK/pg/pwfile")
if [ -n "$PGOS" ]; then chown -R "$PGOS" "$WORK/pg"; fi
PGPORT=$(free_port)
as_pg "$PGBIN/initdb" -D "$WORK/pg/data" -U admin --auth=scram-sha-256 --pwfile="$WORK/pg/pwfile" \
    -E UTF8 --locale=C >"$WORK/initdb.log"
rm -f "$WORK/pg/pwfile"
start_postgres() {
    PG_STARTED=1
    as_pg "$PGBIN/pg_ctl" -D "$WORK/pg/data" -l "$WORK/pg/postgres.log" -w start \
        -o "-p $PGPORT -c listen_addresses=127.0.0.1 -c unix_socket_directories='' -c max_connections=100" >/dev/null
}
start_postgres

export PGHOST=127.0.0.1 PGPORT PGSSLMODE=disable PGPASSWORD="$PASSWORD"
printf "CREATE ROLE notes LOGIN PASSWORD '%s';\nCREATE DATABASE notes OWNER notes;\n" "$PASSWORD" |
    "$PGBIN/psql" -X -q -w -v ON_ERROR_STOP=1 -U admin -d postgres
export PGUSER=notes PGDATABASE=notes
"$PGBIN/psql" -X -q -w -v ON_ERROR_STOP=1 -f "$HERE/schema.sql"
"$PGBIN/psql" -X -At -w -c 'SHOW server_version'

export DB_POOL_SIZE=${DB_POOL_SIZE:-16} ARGON2_MEMORY_KIB=${ARGON2_MEMORY_KIB:-19456} ARGON2_PASSES=${ARGON2_PASSES:-2}

wait_for_health() {
    local expected=$1 code deadline=$((SECONDS + 30))
    while [ "$SECONDS" -lt "$deadline" ]; do
        kill -0 "$SERVER_PID" 2>/dev/null || { echo "server exited while waiting for health $expected" >&2; return 1; }
        code=$(curl -sS --noproxy '*' -m 8 -o /dev/null -w '%{http_code}' "http://127.0.0.1:$PORT/healthz" 2>/dev/null) || code=000
        if [ "$code" = "$expected" ]; then return; fi
        sleep 0.05
    done
    echo "expected /healthz $expected, got $code" >&2
    return 1
}

start_server() { # $1 = token lifetime
    PORT=$(free_port)
    export PORT
    TOKEN_TTL_SECONDS=$1 "${SERVER[@]}" >>"$WORK/server.log" 2>&1 &
    SERVER_PID=$!
    wait_for_health 200
}

PATH="$PATH:$PGBIN"
failed=0

echo "== token expiry (TOKEN_TTL_SECONDS=4)"
start_server 4
python3 "$HERE/conformance.py" "http://127.0.0.1:$PORT" --token-ttl 4 -k expired_token -k normal_flow || failed=1
stop_server

echo "== conformance"
start_server 3600
if [ "${CHECK_DB_RECOVERY:-}" = 1 ]; then
    echo "== PostgreSQL recovery (same Notes API process)"
    as_pg "$PGBIN/pg_ctl" -D "$WORK/pg/data" -m fast -w stop >/dev/null
    PG_STARTED=""
    wait_for_health 503
    start_postgres
    wait_for_health 200
fi
python3 "$HERE/conformance.py" "http://127.0.0.1:$PORT" --token-ttl 3600 --pg-dsn "dbname=notes" "${CONFORMANCE_FLAGS[@]}" || failed=1

if [ "${SKIP_LOAD:-}" != 1 ]; then
    conns=${LOAD_CONNS:-32}
    warm=${LOAD_WARMUP:-3}
    secs=${LOAD_SECONDS:-10}
    for mix in read write; do
        echo "== load: $mix-heavy"
        "$LOADGEN" "$PORT" "$mix" -c "$conns" -w "$warm" -d "$secs" || failed=1
    done
    kill -0 "$SERVER_PID" 2>/dev/null || { echo "server died under load" >&2; failed=1; }
    stop_server
    # The same generator against a canned reply: its own ceiling on this machine.
    PORT=$(free_port)
    "$LOADGEN" "$PORT" stub &
    STUB_PID=$!
    sleep 0.3
    for mix in read write; do
        echo "== generator ceiling: $mix-heavy against a stub"
        "$LOADGEN" "$PORT" "$mix" -c "$conns" -w 1 -d 5 || failed=1
    done
fi

[ "$failed" = 0 ] && echo "RESULT: PASS ($IMPL)" || echo "RESULT: FAIL ($IMPL)"
exit "$failed"
