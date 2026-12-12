#!/usr/bin/env bash
# kill-durability-crud.sh: the CRUD meaning of `make kill-durability`.
#
#   A write loop POSTs invoices to the REAL service binary (over its real HTTP API) backed by a REAL
#   Postgres. The service process is SIGKILLed mid-loop (kill -9: no shutdown hook, no flush), restarted,
#   and then EVERY write the loop saw acknowledged (HTTP 201 create / 200 move) must be present, and no
#   row may be half-written (empty id, malformed amount, unknown status).
#
# What it proves: the service never acknowledges a write that is not committed (ack-after-commit
# ordering through the pgx pool) and that a killed service leaves no partial row. What it does NOT
# prove: Postgres's own fsync/WAL durability (Postgres is not killed here; that is Postgres's contract).
# The service runs as a host process built from this module (no image build, no pull); Postgres is a
# throwaway container from the LOCAL image (E2E_PG_IMAGE, default postgres:17-alpine; never pulled).
#
# Knobs: KD_WORKERS (4), KD_RUN_SECONDS before the kill (2), KD_MIN_ACKS (20, vacuity guard).
# Exit: 0 OK, 1 durability violated or the scenario could not prove anything, 2 environment missing.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

bad() { echo "kill-durability: FAIL: $*" >&2; }
step() { echo "kill-durability: $*"; }
command -v docker >/dev/null 2>&1 || { bad "docker is not installed; this check cannot run"; exit 2; }
docker info >/dev/null 2>&1 || { bad "the docker daemon is not reachable; this check cannot run"; exit 2; }
command -v curl >/dev/null 2>&1 || { bad "curl is not installed"; exit 2; }
image="${E2E_PG_IMAGE:-postgres:17-alpine}"
docker image inspect "$image" >/dev/null 2>&1 || { bad "local image $image missing (this script never pulls)"; exit 2; }
cmds=(cmd/*/); [ "${#cmds[@]}" -eq 1 ] || { bad "expected exactly one cmd/<service> directory"; exit 2; }

WORKERS="${KD_WORKERS:-4}"; RUN_SECONDS="${KD_RUN_SECONDS:-2}"; MIN_ACKS="${KD_MIN_ACKS:-20}"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/kill-durability-crud.XXXXXX")"
NAME="kd-pg-$$-$RANDOM"; SVC_PID=""; WORKER_PIDS=()
cleanup() {
  [ -n "$SVC_PID" ] && kill -9 "$SVC_PID" >/dev/null 2>&1 || true
  [ "${#WORKER_PIDS[@]}" -gt 0 ] && kill ${WORKER_PIDS[@]+"${WORKER_PIDS[@]}"} >/dev/null 2>&1 || true
  docker rm -f "$NAME" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

free_port() { python3 -c 'import socket;s=socket.socket();s.bind(("127.0.0.1",0));print(s.getsockname()[1]);s.close()'; }
psql_q() { docker exec -i "$NAME" psql -U postgres -h 127.0.0.1 -qtAX "$@"; }

step "build the service binary"
go build -o "$WORK/svc" "./${cmds[0]}" || { bad "go build failed"; exit 1; }

step "start Postgres ($image, local) and apply migrations"
# A per-run random password for the throwaway container: never a literal in the repo.
pgpw="pg$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
docker run -d --init --rm --cpus 2 --pids-limit 2048 --name "$NAME" -e POSTGRES_PASSWORD="$pgpw" -p 127.0.0.1::5432 "$image" >/dev/null
for _ in $(seq 1 60); do docker exec "$NAME" pg_isready -U postgres -h 127.0.0.1 >/dev/null 2>&1 && break; sleep 1; done
docker exec "$NAME" pg_isready -U postgres -h 127.0.0.1 >/dev/null 2>&1 || { bad "postgres never became ready"; exit 1; }
sleep 1
PGPORT_HOST="$(docker port "$NAME" 5432/tcp | head -n1 | sed 's/.*://')"
for f in migrations/*.sql; do psql_q -v ON_ERROR_STOP=1 <"$f" >/dev/null || { bad "migration $f failed"; exit 1; }; done

API_PORT="$(free_port)"; HEALTH_PORT="$(free_port)"
# The API requires a bearer token (a per-run random one; loopback bind is the default).
API_AUTH_TOKENS="kd-$(od -An -N16 -tx1 /dev/urandom | tr -d ' \n')"
export DATABASE_URL="postgres://postgres:${pgpw}@127.0.0.1:${PGPORT_HOST}/postgres?sslmode=disable" API_PORT HEALTH_PORT API_AUTH_TOKENS

start_svc() {
  "$WORK/svc" >>"$WORK/svc.log" 2>&1 &
  SVC_PID=$!
  for _ in $(seq 1 100); do
    [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:${HEALTH_PORT}/readyz" || true)" = 200 ] && return 0
    kill -0 "$SVC_PID" 2>/dev/null || break
    sleep 0.2
  done
  bad "the service never became ready"; tail -20 "$WORK/svc.log" >&2; exit 1
}

step "start the service and run the write loop (${WORKERS} workers)"
start_svc
: >"$WORK/acks.txt"; : >"$WORK/attempts.txt"
worker() {
  local w=$1 n=0 code
  while :; do
    n=$((n + 1)); local id="kd-$w-$n"
    echo "create $id" >>"$WORK/attempts.txt"
    code="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer ${API_AUTH_TOKENS}" -X POST "http://127.0.0.1:${API_PORT}/invoices" -d "{\"id\":\"$id\",\"amount\":\"$n.50\"}" || true)"
    [ "$code" = 201 ] && echo "create $id" >>"$WORK/acks.txt"
    echo "move $id" >>"$WORK/attempts.txt"
    code="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer ${API_AUTH_TOKENS}" -X POST "http://127.0.0.1:${API_PORT}/invoices/$id/status" -d '{"status":"issued"}' || true)"
    [ "$code" = 200 ] && echo "move $id" >>"$WORK/acks.txt"
  done
}
for w in $(seq 1 "$WORKERS"); do worker "$w" 2>/dev/null & WORKER_PIDS+=($!); done
sleep "$RUN_SECONDS"

step "SIGKILL the service mid-loop (kill -9, no graceful stop)"
kill -9 "$SVC_PID"; wait "$SVC_PID" 2>/dev/null || true; SVC_PID=""
sleep 0.5
kill ${WORKER_PIDS[@]+"${WORKER_PIDS[@]}"} >/dev/null 2>&1 || true; wait ${WORKER_PIDS[@]+"${WORKER_PIDS[@]}"} 2>/dev/null || true; WORKER_PIDS=()

acks="$(wc -l <"$WORK/acks.txt" | tr -d ' ')"; attempts="$(wc -l <"$WORK/attempts.txt" | tr -d ' ')"
step "writes attempted=$attempts acknowledged=$acks"
if [ "$acks" -lt "$MIN_ACKS" ]; then
  bad "only $acks acknowledged writes (< $MIN_ACKS): the loop proved nothing (API not serving?)"; tail -10 "$WORK/svc.log" >&2; exit 1
fi
if [ "$attempts" -le "$acks" ]; then
  bad "no write was in flight at the kill (attempts=$attempts acks=$acks): the kill was not mid-write"; exit 1
fi

step "restart the service and verify every acknowledged write"
start_svc
missing=0
while read -r op id; do
  if [ "$op" = create ]; then q="SELECT count(*) FROM invoices WHERE id='$id'"; want=1
  else q="SELECT count(*) FROM invoices WHERE id='$id' AND status='issued'"; want=1; fi
  [ "$(psql_q -c "$q")" = "$want" ] || { bad "acknowledged '$op $id' is NOT present after the kill"; missing=$((missing + 1)); }
done <"$WORK/acks.txt"
[ "$missing" -eq 0 ] || { bad "$missing acknowledged write(s) lost"; exit 1; }

half="$(psql_q -c "SELECT count(*) FROM invoices WHERE id='' OR amount !~ '^[0-9]+([.][0-9]+)?\$' OR status NOT IN ('draft','issued','paid','void')")"
[ "$half" = 0 ] || { bad "$half half-written row(s) after the kill"; exit 1; }
# Read-back through the real API after the restart, for the first acknowledged create.
first="$(awk '$1=="create"{print $2; exit}' "$WORK/acks.txt")"
[ "$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer ${API_AUTH_TOKENS}" "http://127.0.0.1:${API_PORT}/invoices/$first")" = 200 ] || { bad "GET $first after restart is not 200"; exit 1; }
step "OK: $acks acknowledged writes all present after SIGKILL + restart; no half rows"
