#!/usr/bin/env bash
# kill-durability-crud.sh: the CRUD meaning of `make kill-durability`.
#
#   A write loop POSTs invoices to the REAL service binary (over its real HTTP API) backed by a REAL
#   Postgres. The service process is SIGKILLed mid-loop (kill -9: no shutdown hook, no flush), restarted,
#   and then EVERY write the loop saw acknowledged (HTTP 201 create / 200 move) must be present, and no
#   row may be half-written (wrong amount, unknown status, status/version mismatch, phantom id).
#
# STRICT: the client records each acknowledged id (create 201 / move 200); after the restart one pass
# asserts every acked write is present AND every present row (acked or in flight) is whole: id known,
# amount equals the client-sent value, status/version consistent, no phantom. Any loss fails.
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
# postgres:17-alpine, pinned by digest (the tag is inside the ref)
image="${E2E_PG_IMAGE:-postgres:17-alpine@sha256:69bacad2d537e24ac7f3e54cf875c3f0c2e8a985a40db3f63d27ab777748cd67}"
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
: >"$WORK/acks.txt"; : >"$WORK/attempts.txt"; : >"$WORK/results.txt"
worker() {
  local w=$1 n=0 code crc
  while :; do
    n=$((n + 1)); local id="kd-$w-$n"
    echo "create $id" >>"$WORK/attempts.txt"
    crc=0; code="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer ${API_AUTH_TOKENS}" -X POST "http://127.0.0.1:${API_PORT}/invoices" -d "{\"id\":\"$id\",\"amount\":\"$n.50\"}")" || crc=$?
    echo "create $id curl=$crc" >>"$WORK/results.txt"
    [ "$code" = 201 ] && echo "create $id" >>"$WORK/acks.txt"
    echo "move $id" >>"$WORK/attempts.txt"
    crc=0; code="$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer ${API_AUTH_TOKENS}" -X POST "http://127.0.0.1:${API_PORT}/invoices/$id/status" -d '{"status":"issued"}')" || crc=$?
    echo "move $id curl=$crc" >>"$WORK/results.txt"
    [ "$code" = 200 ] && echo "move $id" >>"$WORK/acks.txt"
  done
}
for w in $(seq 1 "$WORKERS"); do worker "$w" 2>/dev/null & WORKER_PIDS+=($!); done
sleep "$RUN_SECONDS"
# An open request at the kill is made certain by an EVENT, not by luck of timing: freeze the service (SIGSTOP; the kernel still
# accepts and queues connections for it), then wait until a request is hung against it (an attempt with no recorded result
# that is still unanswered a beat later). The SIGKILL below then lands on a service with requests open. Bounded: 5 s.
kill -STOP "$SVC_PID"
for _ in $(seq 1 50); do
  if [ "$(wc -l <"$WORK/attempts.txt")" -gt "$(wc -l <"$WORK/results.txt")" ]; then sleep 0.3
    [ "$(wc -l <"$WORK/attempts.txt")" -gt "$(wc -l <"$WORK/results.txt")" ] && break
  fi
  sleep 0.1
done

step "SIGKILL the service mid-loop (kill -9, no graceful stop)"
kill -9 "$SVC_PID"; wait "$SVC_PID" 2>/dev/null || true; SVC_PID=""
sleep 0.5
kill ${WORKER_PIDS[@]+"${WORKER_PIDS[@]}"} >/dev/null 2>&1 || true; wait ${WORKER_PIDS[@]+"${WORKER_PIDS[@]}"} 2>/dev/null || true; WORKER_PIDS=()

acks="$(wc -l <"$WORK/acks.txt" | tr -d ' ')"; attempts="$(wc -l <"$WORK/attempts.txt" | tr -d ' ')"
step "writes attempted=$attempts acknowledged=$acks"
if [ "$acks" -lt "$MIN_ACKS" ]; then
  bad "only $acks acknowledged writes (< $MIN_ACKS): the loop proved nothing (API not serving?)"; tail -10 "$WORK/svc.log" >&2; exit 1
fi
[ -z "${KD_INJECT_PRE:-}" ] || eval "$KD_INJECT_PRE"   # test hook (kill-durability-crud-mutants.sh): never set in a real run
# The EXACT in-flight property: a request whose connection was OPEN when the kill landed ends with curl exit 52 (empty reply) or
# 56 (receive failure). A request started after the kill ends 7 (refused), so a count of attempts-minus-acks (which post-kill
# refusals and non-2xx replies inflate) proves nothing; only a broken open connection proves the kill was mid-write.
inflight="$(grep -c -E ' curl=(52|56)$' "$WORK/results.txt" || true)"
step "requests in flight at the kill (connection broken mid-request, curl 52/56): $inflight (results by curl exit: $(sed -n 's/.* curl=//p' "$WORK/results.txt" | sort | uniq -c | tr -s ' \n' ' '))"
if [ "$inflight" -lt 1 ]; then
  bad "no request was in flight at the kill (attempts=$attempts acks=$acks, none ended curl 52/56): the kill was not mid-write"; exit 1
fi

step "restart the service and verify every acknowledged write"
start_svc
# One dump of every row, then ONE strict pass (no per-row docker exec: stays well under 15 s).
# Strict means: (1) every acknowledged write is present (a create's row exists; a move's row is
# 'issued'); (2) EVERY present row, acknowledged or in flight at the kill, is WHOLE by construction:
# the id is one a worker attempted, the amount is exactly the "<n>.50" the id's client sent (a
# checksum of the request, so a torn/partial value cannot pass), the status is draft or issued, and
# version agrees with status (draft=0, issued=1: a status change without its version bump, or the
# reverse, is a half-applied move); (3) 'issued' only where a move was attempted (no phantom writes).
psql_q -c "SELECT id||'|'||amount||'|'||status||'|'||version FROM invoices" >"$WORK/rows.txt" || { bad "could not read the rows back"; exit 1; }
verdict="$(awk -F'|' '
  FILENAME==ARGV[1] { split($0, a, " "); if (a[1]=="create") cr[a[2]]=1; else mv[a[2]]=1; next }
  FILENAME==ARGV[2] { split($0, a, " "); if (a[1]=="create") ackc[a[2]]=1; else ackm[a[2]]=1; next }
  { n++; id=$1; row[id]=1; st[id]=$3
    if (id !~ /^kd-[0-9]+-[0-9]+$/ || !(id in cr)) { print "phantom or malformed row id=[" id "]"; next }
    k=id; sub(/^kd-[0-9]+-/, "", k)
    if ($2 != k ".50") print "row " id " amount [" $2 "] is not the client-sent " k ".50"
    if ($3 != "draft" && $3 != "issued") print "row " id " status [" $3 "] is not draft|issued"
    else if ($4 != ($3=="issued" ? 1 : 0)) print "row " id " version [" $4 "] disagrees with status " $3 " (half-applied move)"
    if ($3=="issued" && !(id in mv)) print "row " id " is issued but no move was ever attempted" }
  END { for (i in ackc) if (!(i in row)) print "acknowledged create " i " LOST"
        for (i in ackm) if (!(i in row) || st[i] != "issued") print "acknowledged move " i " LOST"
        print "ROWS " n+0 }' "$WORK/attempts.txt" "$WORK/acks.txt" "$WORK/rows.txt")"
problems="$(printf '%s\n' "$verdict" | grep -v '^ROWS ' || true)"
if [ -n "$problems" ]; then
  printf '%s\n' "$problems" | head -10 >&2
  bad "$(printf '%s\n' "$problems" | wc -l | tr -d ' ') strict durability violation(s) after the kill (acknowledged write lost or row not whole)"; exit 1
fi
rows="$(printf '%s\n' "$verdict" | sed -n 's/^ROWS //p')"
[ "$rows" -ge "$(grep -c '^create ' "$WORK/acks.txt")" ] || { bad "fewer rows ($rows) than acknowledged creates"; exit 1; }
# Read-back through the real API after the restart, for the first acknowledged create.
first="$(awk '$1=="create"{print $2; exit}' "$WORK/acks.txt")"
[ "$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer ${API_AUTH_TOKENS}" "http://127.0.0.1:${API_PORT}/invoices/$first")" = 200 ] || { bad "GET $first after restart is not 200"; exit 1; }
step "OK: $acks acknowledged writes all present after SIGKILL + restart; $rows rows all whole"
