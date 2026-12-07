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
# MATERIALIZE INDEX, MATERIALIZE PROJECTION, COMMENT COLUMN. scripts/clickhouse-check.sh holds the real allowlist (it PARSES the statement);
# this runner repeats it as a second, coarser line. Anything else is refused, and app_migrator holds no privilege for it either.
# DESTRUCTIVE changes (MODIFY TTL, MODIFY COLUMN, DROP PARTITION) are a marked file NNNN_name_destructive.sql with a '-- guard: app.<table>'
# line. They are REFUSED by default. An operator runs them with MIGRATE_ALLOW_DESTRUCTIVE=<version> AND MIGRATE_EXPECT_ROWS=<the table's
# current row count>; the runner counts the rows first and refuses on a mismatch (the operator looked at the table), then runs the
# statement as ch_admin. Every refusal happens before the ledger is touched.
# It REFUSES (exit 1) on: a file that is not NNNN_snake.sql, a duplicate number, a gap, a file that is not exactly one statement
# starting with CREATE or ALTER, a GRANT/REVOKE/SYSTEM/USE/SET/transaction statement or CREATE DATABASE, an applied version whose
# file is missing or changed, a new file numbered below an applied one, and a DIRTY ledger.
# LOCK: the table app_meta.migration_lock is created for the whole run (CREATE TABLE is atomic: only one creator wins) and dropped on
# exit. A second migrator polls up to MIGRATE_LOCK_WAIT seconds (default 60), then exits 75 with "REFUSE: lock: another migration is
# running". The lock is an in-memory table: a server restart clears a stale one; after a killed migrator, drop it as ch_admin.
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
M=${MIGRATIONS_DIR:-/migrations}
WAIT=${MIGRATE_LOCK_WAIT:-60}
[[ $WAIT =~ ^[0-9]+$ ]] || { echo "REFUSE: MIGRATE_LOCK_WAIT must be a whole number of seconds" >&2; exit 1; }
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
  body=$(grep -vE '^[[:space:]]*(--|#)' "$f" || true)
  semis=${body//[!;]/}
  [ "${#semis}" -eq 1 ] || die "statements: $b must hold exactly one statement ending in ';' (found ${#semis} semicolons)"
  if [[ $b == *_destructive.sql ]]; then
    dest[$v]=1
    grep -qiE '^[[:space:]]*ALTER[[:space:]]+TABLE[[:space:]]+app\.[a-z0-9_]+[[:space:]]+(MODIFY[[:space:]]+(TTL|COLUMN)|DROP[[:space:]]+PARTITION)' <<<"$body" || die "statements: $b must be ALTER TABLE app.<t> MODIFY TTL|MODIFY COLUMN|DROP PARTITION"
    grep -qiE '\b(GRANT|REVOKE|TRUNCATE|DETACH|ATTACH|SYSTEM|KILL|BEGIN|COMMIT|ROLLBACK|USE|SET|DATABASE)\b' <<<"$body" && die "statements: $b uses a statement the runner refuses (grants, transactions, USE, SET)"
    gt=$(sed -nE 's/^--[[:space:]]*guard:[[:space:]]*app\.([a-z0-9_]+)[[:space:]]*$/\1/p' "$f" | head -1)
    [ -n "$gt" ] || die "statements: $b needs a '-- guard: app.<table>' line"
    grd[$v]=$gt
  else
    grep -qiE '^[[:space:]]*(CREATE|ALTER)[[:space:]]' <<<"$body" || die "statements: $b must start with CREATE or ALTER"
    grep -qiE '\b(GRANT|REVOKE|DROP|TRUNCATE|DETACH|ATTACH|SYSTEM|KILL|BEGIN|COMMIT|ROLLBACK|USE|SET)\b' <<<"$body" && die "statements: $b uses a statement the runner refuses (grants, drops, transactions, USE, SET); destructive changes are a *_destructive.sql file run by an operator"
    grep -qiE '^[[:space:]]*ALTER\b.*\b(MODIFY|REMOVE|CLEAR|REPLACE|MOVE|FREEZE|FETCH|RESET|APPLY|UPDATE|DELETE|RENAME)\b' <<<"$body" && die "statements: $b has an ALTER action outside the allowlist (ADD COLUMN/INDEX/PROJECTION, MATERIALIZE INDEX/PROJECTION, COMMENT COLUMN)"
    grep -qiE '\b(DEFINER|SECURITY|storage_policy|disk)\b|\b(url|file|remote|remoteSecure|s3|s3Cluster|hdfs|jdbc|odbc|mysql|postgresql|mongodb|sqlite|cluster|clusterAllReplicas|numbers|generateRandom|input|executable|merge)[[:space:]]*\(' <<<"$body" && die "statements: $b names a table function, DEFINER, SQL SECURITY or a disk/storage_policy setting"
  fi
  grep -qiE '^[[:space:]]*CREATE[[:space:]]+DATABASE\b' <<<"$body" && die "statements: $b creates a database; databases are made by the bootstrap job"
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
