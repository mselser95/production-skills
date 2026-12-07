#!/usr/bin/env bash
# migrate.sh - forward-only migration runner. Applies MIGRATIONS_DIR/NNNN_name.sql in order. The statement runs as app_migrator; the
# ledger (app_meta.schema_migrations: version, name, sha256 checksum, state) is written by a DIFFERENT account, app_ledger, whose only
# privileges are SELECT/INSERT on that table and CREATE/DROP of the lock table. A migration can therefore not forge, edit or drop the
# ledger: the server refuses it. Both connect over TLS with the server certificate verified.
# DDL IS NOT TRANSACTIONAL on ClickHouse: there is no BEGIN and no rollback. So a file is exactly ONE statement, created with
# IF NOT EXISTS where the engine has it. One CREATE/ALTER is atomic per object on the Atomic database engine (the table appears whole or
# not at all), but a half-failed migration can still leave: a created table whose later ALTER never ran (a second file), or a
# materialized view whose target exists. The ledger then holds that version as 'started' (DIRTY) and the runner REFUSES to continue.
# ALLOWED in a normal file: CREATE TABLE, CREATE MATERIALIZED VIEW (TO app.x), and ALTER TABLE with ADD COLUMN, ADD INDEX, ADD PROJECTION,
# MATERIALIZE INDEX, MATERIALIZE PROJECTION, COMMENT COLUMN. The ONE classifier is migration_policy.py (it PARSES the statement; the check
# and this runner run the same file). Anything else is refused, and app_migrator holds no privilege for it either.
# DESTRUCTIVE changes (ONE of MODIFY TTL, MODIFY COLUMN, DROP PARTITION, on the guarded table) are a marked file NNNN_name_destructive.sql with a '-- guard: app.<table>'
# line. They are REFUSED by default. An operator runs them with MIGRATE_ALLOW_DESTRUCTIVE=<version> AND MIGRATE_EXPECT_ROWS=<the table's
# current row count>; the runner counts the rows first and refuses on a mismatch (the operator looked at the table), then runs the
# statement as ch_admin. Every refusal happens before the ledger is touched.
# It REFUSES (exit 1) on: a file that is not NNNN_snake.sql, a duplicate number, a gap, anything the classifier refuses, an applied version whose
# file is missing or changed, a new file numbered below an applied one, and a DIRTY ledger.
# LOCK: the table app_meta.migration_lock is created for the whole run (CREATE TABLE is atomic: only one creator wins) and dropped on
# exit. A second migrator polls up to MIGRATE_LOCK_WAIT seconds (default 60), then exits 75 with "REFUSE: lock: another migration is
# running". The lock is an in-memory table: a server restart clears a stale one; after a killed migrator, drop it as ch_admin.
set -euo pipefail
# shellcheck source=/dev/null
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
M=${MIGRATIONS_DIR:-/migrations}
WAIT=${MIGRATE_LOCK_WAIT:-60}
[[ $WAIT =~ ^[0-9]+$ ]] || { echo "REFUSE: MIGRATE_LOCK_WAIT must be a whole number of seconds" >&2; exit 1; }
POLICY=$(dirname "${BASH_SOURCE[0]}")/migration_policy.py
# ONE classifier decides what a migration may be (migration_policy.py, the same file the hermetic check runs): it runs BEFORE this script
# connects to anything (before any client config is written). The pinned ClickHouse image has no python3, so there dc() (lib.sh) runs it on the host and passes the RECEIPT, a
# sha256 over the classifier and every migration, which is recomputed here: a file edited after the check, or no check at all, is refused.

# MIGRATE_POLICY_MODE=receipt forces the receipt branch (only ever stricter; the hermetic test uses it where python3 exists).
if [ "${MIGRATE_POLICY_MODE:-}" != receipt ] && command -v python3 >/dev/null 2>&1; then
  python3 -I "$POLICY" "$M" || exit 1
else
  # what this proves: the files THIS runner sees are byte-for-byte (names, lengths, content) the files a host classified. It does NOT prove
  # anyone classified them: the receipt is a plain hash, anyone can compute one. The remaining barrier is the migrator's grants (10-roles.sql).
  want=$({ for f in "$POLICY" "$M"/*.sql; do printf '%s\0%s\0' "${f##*/}" "$(wc -c <"$f" | tr -d ' ')"; cat "$f"; printf '\0'; done; } 2>/dev/null | sha256sum | cut -d' ' -f1)
  { [ -n "${MIGRATE_POLICY_RECEIPT:-}" ] && [ "$MIGRATE_POLICY_RECEIPT" = "$want" ]; } || { echo "REFUSE: policy: MIGRATE_POLICY_RECEIPT is missing or does not match the files this runner sees (a match proves only that these are the files a host classified, not that anyone did; the migrator's grants are the remaining barrier). Run through clickhouse/bootstrap/dc.sh, which classifies on the host first" >&2; exit 1; }
fi
CNF_M=$(mktemp); CNF_L=$(mktemp); CNF_A=$(mktemp); HAVE_LOCK=0
cleanup() {
  if [ "$HAVE_LOCK" = 1 ]; then clickhouse-client --config-file "$CNF_L" -q "DROP TABLE IF EXISTS app_meta.migration_lock" </dev/null >/dev/null 2>&1 || true; fi
  rm -f "$CNF_M" "$CNF_L" "$CNF_A"
}
trap cleanup EXIT
mk_cnf "$CNF_M" app_migrator /run/secrets/ch_migrator_password tcp
mk_cnf "$CNF_L" app_ledger /run/secrets/ch_ledger_password tcp
mig() { clickhouse-client --config-file "$CNF_M" -d app; }
adm() { clickhouse-client --config-file "$CNF_A" -d app "$@"; }
# </dev/null: with -q the client appends stdin to an INSERT, so a caller with an open stdin would hang
led() { clickhouse-client --config-file "$CNF_L" "$@" </dev/null; }
die() { echo "REFUSE: $*" >&2; exit 1; }

files=(); declare -A seen=() dest=() grd=(); n=0
for f in "$M"/*.sql; do
  [ -e "$f" ] || die "gap: no migration files in $M"
  b=${f##*/}
  [[ $b =~ ^([0-9]{4})_[a-z0-9_]+\.sql$ ]] || die "name: $b is not NNNN_snake_case.sql"
  v=$((10#${BASH_REMATCH[1]}))
  [ -z "${seen[$v]:-}" ] || die "duplicate: version $v appears twice"
  seen[$v]=1; n=$((n+1))
  [ "$v" -eq "$n" ] || die "gap: expected version $n, found $v ($b)"
  if [[ $b == *_destructive.sql ]]; then
    dest[$v]=1
    # the classifier (above) already proved: ONE statement, ONE allowed destructive action, on exactly the table this guard names
    gt=$(sed -nE 's/^--[[:space:]]*guard:[[:space:]]*app\.([a-z0-9_]+)[[:space:]]*$/\1/p' "$f" | head -1)
    [ -n "$gt" ] || die "statements: $b needs a '-- guard: app.<table>' line"
    grd[$v]=$gt
  fi
  files+=("$f")
done

led -q 'SELECT 1 FROM app_meta.schema_migrations LIMIT 1' >/dev/null 2>&1 || die "ledger: app_meta.schema_migrations is not readable; run the bootstrap job (init.sh) first"
# one lock for the whole run: CREATE TABLE is atomic, so exactly one migrator wins
lock_sql="CREATE TABLE app_meta.migration_lock (x UInt8) ENGINE = Memory COMMENT 'host=$(hostname) pid=$$ utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)'"
waited=0
until led -q "$lock_sql" >/dev/null 2>&1; do
  if [ "$waited" -ge "$WAIT" ]; then
    holder=$(led -q "SELECT comment FROM system.tables WHERE database = 'app_meta' AND name = 'migration_lock'" 2>/dev/null || true)
    echo "REFUSE: lock: another migration is running (waited ${WAIT}s; holder: ${holder:-unknown})" >&2; exit 75
  fi
  sleep 1; waited=$((waited+1))
done
HAVE_LOCK=1

dirty=$(led -q "SELECT version, name FROM (SELECT version, any(name) AS name, max(toUInt8(state)) AS st FROM app_meta.schema_migrations GROUP BY version) WHERE st = 1 ORDER BY version LIMIT 1 FORMAT TSV")
if [ -n "$dirty" ]; then
  IFS=$'\t' read -r dv dn <<<"$dirty"
  die "DIRTY: ${dn}.sql (version $dv) was started and never finished. Its DDL may be partly applied: inspect the schema, make the file safe to re-run, then as ch_admin run: ALTER TABLE app_meta.schema_migrations DELETE WHERE version = $dv SETTINGS mutations_sync = 2; and run the migrator again"
fi
declare -A have=(); maxv=0
while IFS=$'\t' read -r v sum; do
  [ -n "$v" ] || continue
  have[$v]=$sum; [ "$v" -le "$maxv" ] || maxv=$v
done < <(led -q "SELECT version, any(checksum) FROM app_meta.schema_migrations GROUP BY version HAVING max(toUInt8(state)) = 2 ORDER BY version FORMAT TSV")
for ((v=1; v<=maxv; v++)); do
  [ -n "${have[$v]:-}" ] || die "out of order: version $v is missing from the ledger below applied version $maxv"
  [ "$v" -le "$n" ] || die "missing file: version $v is applied but has no file"
  sum=$(sha256sum "${files[$((v-1))]}" | cut -d' ' -f1)
  [ "$sum" = "${have[$v]}" ] || die "checksum: ${files[$((v-1))]##*/} changed after it was applied"
done
for ((v=maxv+1; v<=n; v++)); do
  [ -n "${dest[$v]:-}" ] || continue
  b=${files[$((v-1))]##*/}
  [ "${MIGRATE_ALLOW_DESTRUCTIVE:-}" = "$v" ] || die "destructive: $b is refused by default (it changes or removes data). An operator who has looked at app.${grd[$v]} runs it with MIGRATE_ALLOW_DESTRUCTIVE=$v MIGRATE_EXPECT_ROWS=<its current row count>"
  [[ ${MIGRATE_EXPECT_ROWS:-} =~ ^[0-9]+$ ]] || die "guard: $b needs MIGRATE_EXPECT_ROWS=<current row count of app.${grd[$v]}>"
  mk_cnf "$CNF_A" ch_admin /run/secrets/ch_admin_password tcp
  rows=$(adm -q "SELECT count() FROM app.${grd[$v]}" </dev/null) || die "guard: cannot count app.${grd[$v]}"
  [ "$rows" = "$MIGRATE_EXPECT_ROWS" ] || die "guard: $b expects app.${grd[$v]} to hold $MIGRATE_EXPECT_ROWS rows, it holds $rows: nothing was run"
done
applied=0
for ((v=maxv+1; v<=n; v++)); do
  f=${files[$((v-1))]}; b=${f##*/}
  sum=$(sha256sum "$f" | cut -d' ' -f1)
  led -q "INSERT INTO app_meta.schema_migrations (version, name, checksum, state) VALUES ($v, '${b%.sql}', '$sum', 'started')"
  if [ -n "${dest[$v]:-}" ]; then run_f=adm; else run_f=mig; fi
  if ! "$run_f" < "$f"; then
    die "failed: $b stopped with an error; the ledger keeps version $v as 'started' (dirty) until you resolve it"
  fi
  led -q "INSERT INTO app_meta.schema_migrations (version, name, checksum, state) VALUES ($v, '${b%.sql}', '$sum', 'applied')"
  echo "applied $b"; applied=$((applied+1))
done
echo "migrate: $applied applied, $n total"
