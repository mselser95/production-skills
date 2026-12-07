#!/bin/bash
# migrate.sh - the forward-only migration runner, inside the tools container. It runs the SAME classifier file as the check
# (bootstrap/cqlclass.py): every file is classified BEFORE anything runs; a refused statement stops the run with nothing applied.
#   migrate.sh                                  normal lane: /migrations/NNNN_name.cql in order, as app_migrator
#   migrate.sh --destructive FILE|- --table app.T --expect-count N   destructive lane, as admin (guardrails do not bind it)
# DDL is NOT transactional in Cassandra. A migration that fails halfway keeps its earlier statements and its ledger row stays
# `started`; every later run refuses it (dirty) until an operator repairs it by hand. Concurrent schema changes cause schema
# disagreement, so ONE lock (lightweight transaction, TTL) covers the whole run and the runner waits for schema agreement
# after every statement.
set -eu
# shellcheck source=/dev/null
. /bootstrap/lib.sh
CL="python3 -I /bootstrap/cqlclass.py"
MIGDIR=${MIGDIR:-/migrations}
LK="INSERT INTO app_ledger.migration_lock (name, owner) VALUES ('migrate', '%s') IF NOT EXISTS USING TTL 600;"
ID="$$.$(date +%s%N)"
mode=normal; dfile=; dtable=; dcount=
while [ $# -gt 0 ]; do case $1 in
  --destructive) mode=destructive; dfile=${2:?}; shift 2;;
  --table) dtable=${2:?}; shift 2;;
  --expect-count) dcount=${2:?}; shift 2;;
  *) echo "migrate: unknown argument $1" >&2; exit 2;; esac; done
W=/tmp/mig.$$; mkdir -p "$W"; trap 'rm -rf "$W"' EXIT
if [ "$mode" = normal ]; then U=app_migrator; cq_prep app_migrator "$S/cassandra_migrator_password"
else U='admin'; cq_prep admin; fi
applied() { cq "$U" -e "$1" | grep -qE '^\s*True\s*$'; }
acquire() {
  local i
  for i in $(seq 1 120); do
    # shellcheck disable=SC2059
    if applied "$(printf "$LK" "$ID")"; then return 0; fi
    [ "$i" -gt 1 ] || echo "migrate: waiting for the migration lock" >&2
    sleep 1
  done
  echo "migrate: could not take the migration lock in 120s (held by $(cq_val "$U" "SELECT owner FROM app_ledger.migration_lock WHERE name='migrate'"))" >&2; return 1
}
release() { cq "$U" -e "DELETE FROM app_ledger.migration_lock WHERE name='migrate' IF owner='$ID';" >/dev/null 2>&1 || true; }
renew() { applied "UPDATE app_ledger.migration_lock USING TTL 600 SET owner='$ID' WHERE name='migrate' IF owner='$ID';" || { echo "migrate: lost the lock" >&2; return 1; }; }
# run_file VERSION FILE LANE [GUARD]: ledger row started -> statements (+agreement) -> applied
run_file() {
  local ver=$1 f=$2 lane=$3 guard=${4:-} sum n s d=$W/s.$1 st
  sum=$($CL sha "$f")
  st=$(cq_val "$U" "SELECT state FROM app_ledger.schema_migrations WHERE version='$ver'")
  if [ -n "$st" ]; then
    local old; old=$(cq_val "$U" "SELECT checksum FROM app_ledger.schema_migrations WHERE version='$ver'")
    [ "$old" = "$sum" ] || { echo "migrate: $ver checksum differs from the ledger (an applied file was edited)" >&2; return 1; }
    [ "$st" = applied ] && { echo "skip $ver (applied)"; return 0; }
    echo "migrate: $ver is $st: a previous run died halfway; repair by hand (DDL is not transactional)" >&2; return 1
  fi
  n=$($CL split "$lane" "$f" "$d" ${guard:+"$guard"})
  cq "$U" -e "INSERT INTO app_ledger.schema_migrations (version, checksum, state, applied_at) VALUES ('$ver', '$sum', 'started', toTimestamp(now()));" >/dev/null
  for s in "$d"/*.cql; do
    renew
    cq "$U" -f "$s" >/dev/null || { echo "migrate: $ver failed at $(basename "$s"); earlier statements stay (DDL is not transactional), ledger state stays 'started'" >&2; return 1; }
    agree "$U"
    # Cassandra gives the creator every permission on a table it creates (DROP, AUTHORIZE, MODIFY...): take them back at once,
    # the keyspace-level privileges (CREATE, ALTER, SELECT) stay. The statement is written by cqlclass.py split from a validated name.
    if [ -f "${s%.cql}.post" ]; then cq "$U" -f "${s%.cql}.post" >/dev/null; fi
  done
  cq "$U" -e "UPDATE app_ledger.schema_migrations SET state='applied', applied_at=toTimestamp(now()) WHERE version='$ver';" >/dev/null
  echo "applied $ver ($n statements)"
}
if [ "$mode" = normal ]; then
  $CL classify "$MIGDIR"/*.cql >/dev/null
  $CL model "$MIGDIR" >/dev/null
  acquire; trap 'release; rm -rf "$W"' EXIT
  for f in "$MIGDIR"/*.cql; do v=$(basename "$f" .cql); run_file "${v%%_*}" "$f" normal; done
else
  [[ $dtable =~ ^app\.[a-z][a-z0-9_]*$ ]] || { echo "migrate: --table app.<name> is required" >&2; exit 2; }
  [[ $dcount =~ ^[0-9]+$ ]] || { echo "migrate: --expect-count N is required (the row count you expect in $dtable)" >&2; exit 2; }
  if [ "$dfile" = - ]; then cat > "$W/d.cql"; dfile=$W/d.cql; fi
  have=$(cq_val admin "SELECT count(*) FROM $dtable")
  [ "$have" = "$dcount" ] || { echo "migrate: $dtable holds ${have:-?} rows, the operator expected $dcount: refusing" >&2; exit 1; }
  acquire; trap 'release; rm -rf "$W"' EXIT
  run_file "D-$($CL sha "$dfile" | cut -c1-12)" "$dfile" destructive "$dtable"
fi
