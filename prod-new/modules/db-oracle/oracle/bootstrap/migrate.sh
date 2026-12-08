#!/usr/bin/env bash
# migrate.sh [repair VERSION] - forward-only migration runner, run inside the server container. Applies MIGRATIONS_DIR/NNNN_name.sql in order.
# ORACLE DDL COMMITS IMPLICITLY and cannot be rolled back, so a migration is never atomic and there is no transaction to wrap a file in. The design:
#  - exactly ONE statement per file, idempotent (CREATE ... IF NOT EXISTS, DROP ... IF EXISTS: both exist from 23ai), so "half done" means "not done";
#  - the ledger lives in a schema nobody can log into (APP_META) and is written by a DIFFERENT account (APP_LEDGER) than the one that runs the DDL
#    (APP_MIGRATOR): a migration cannot read, forge, edit or drop it. The row is written `started` BEFORE the statement and `applied` after;
#  - a run killed in the middle leaves a `started` row: the next run REFUSES (exit 1, "DIRTY") until an operator inspects the schema and runs
#    `migrate.sh repair VERSION`, which deletes exactly that `started` row (an applied row is never touched); the file is then re-applied;
#  - LOCK: one session holds `SELECT ... FROM app_meta.migration_lock FOR UPDATE WAIT n` for the whole run. A row lock dies with its session, so a
#    killed runner never leaves a stale lock. A second runner waits MIGRATE_LOCK_WAIT seconds (default 60), then exits 75 "REFUSE: lock: ...".
#    (DBMS_LOCK needs an extra EXECUTE grant and the lock names are instance-wide; a row lock needs neither.)
# It REFUSES (exit 1) on: a bad name, a duplicate, a gap, a file that is not exactly one statement, a forbidden statement (GRANT, user/role/profile/
# tablespace/PDB DDL, ALTER SYSTEM/SESSION SET CONTAINER, forbidden option or pack names), a destructive statement without a `-- destructive-ack:`
# line (DROP, TRUNCATE, PURGE, ALTER ... DROP, MODIFY, RENAME), an applied version whose file is missing or changed, an out-of-order ledger and a
# DIRTY ledger. After the migrations it runs grants.sql (as the owner) so the two app roles see every table.
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
M=${MIGRATIONS_DIR:-/migrations}
WAIT=${MIGRATE_LOCK_WAIT:-60}
DDLWAIT=${MIGRATE_DDL_LOCK_TIMEOUT:-30}
S=${SECRETS_DIR:-/run/secrets}
[[ $WAIT =~ ^[0-9]+$ ]] || { echo "REFUSE: MIGRATE_LOCK_WAIT must be a whole number of seconds" >&2; exit 1; }
[[ $DDLWAIT =~ ^[0-9]+$ ]] || { echo "REFUSE: MIGRATE_DDL_LOCK_TIMEOUT must be a whole number of seconds" >&2; exit 1; }
die() { echo "REFUSE: $*" >&2; exit 1; }
mig() { ora app_migrator "$S/oracle_migrator_password"; }
led() { ora app_ledger "$S/oracle_ledger_password"; }
LOCKPID=""
trap '[ -z "$LOCKPID" ] || kill "$LOCKPID" 2>/dev/null || true' EXIT
# lock_session: a background sqlplus as the ledger account that takes the row lock and keeps its session until this script ends or is killed.
take_lock() {
  local pw; pw=$(read_secret "$S/oracle_ledger_password") || exit 1
  coproc LOCK { { printf 'whenever sqlerror exit failure\nset heading off feedback off pagesize 0 verify off define off\nconnect app_ledger/"%s"@//%s\n' "$pw" "$ORA_SVC"
      printf "SELECT 'LOCKED' FROM app_meta.migration_lock WHERE id = 1 FOR UPDATE WAIT %s;\n" "$WAIT"; cat; } | sqlplus -S -L /nolog 2>&1; }
  LOCKPID=$LOCK_PID
  local got=""
  IFS= read -r got <&"${LOCK[0]}" || got=""
  while [ -n "$got" ] && [ "$got" != "LOCKED" ] && ! [[ $got =~ ^(ORA|SP2)- ]]; do IFS= read -r got <&"${LOCK[0]}" || got=""; done
  if [ "$got" != "LOCKED" ]; then
    case $got in
      ORA-30006*|ORA-00054*) echo "REFUSE: lock: another migration is running (waited ${WAIT}s: $got)" >&2; exit 75;;
      *) echo "REFUSE: lock: could not take the migration lock (${got:-no answer})" >&2; exit 1;;
    esac
  fi
}

if [ "${1:-}" = "repair" ]; then
  [[ ${2:-} =~ ^[0-9]+$ ]] || die "usage: migrate.sh repair VERSION"
  take_lock
  n=$(printf "set serveroutput on\nBEGIN DELETE FROM app_meta.schema_migrations WHERE version = %d AND state = 'started'; DBMS_OUTPUT.PUT_LINE('DELETED=' || SQL%%ROWCOUNT); COMMIT; END;\n/\n" "$((10#$2))" | led | grep -o 'DELETED=[0-9]*' || true)
  [ "$n" = "DELETED=1" ] || die "repair: version $2 has no 'started' row (an applied version is never repaired)"
  echo "repair: removed the started row of version $((10#$2)); run the migrator again"; exit 0
fi

# ---- static checks of the files (no database needed) ----
FORBID='\b(GRANT|REVOKE|CREATE[[:space:]]+(OR[[:space:]]+REPLACE[[:space:]]+)?(USER|ROLE|PROFILE|TABLESPACE|DIRECTORY|PLUGGABLE|DATABASE[[:space:]]+LINK|AUDIT)|ALTER[[:space:]]+(USER|ROLE|PROFILE|TABLESPACE|SYSTEM|DATABASE|PLUGGABLE)|DROP[[:space:]]+(USER|ROLE|PROFILE|TABLESPACE|PLUGGABLE|DIRECTORY|DATABASE)|AUDIT|NOAUDIT|CONTAINER|ADMINISTER|SHUTDOWN|STARTUP)\b'
OPTPACK='DGMGRL|DATA[[:space:]]+GUARD|STANDBY[[:space:]]+DATABASE|LOG_ARCHIVE_DEST|ACTIVE_DATA_GUARD|CLUSTER_DATABASE|SRVCTL|RAC[[:space:]]+ONE[[:space:]]+NODE|APPLICATION[[:space:]]+CONTINUITY|DBMS_WORKLOAD_CAPTURE|DBMS_WORKLOAD_REPLAY|DBMS_SQLPA|DBMS_RESOURCE_MANAGER|DBMS_FLASHBACK\.TRANSACTION_BACKOUT|FLASHBACK_TRANSACTION_QUERY|MOVE[[:space:]]+DATAFILE|POINT[[:space:]]+IN[[:space:]]+TIME|RECOVER[[:space:]]+TABLE|HEAT_MAP|DBMS_ILM|ILM[[:space:]]+POLICY|ZONEMAP|DBMS_AUTO_INDEX|AUTOMATIC[[:space:]]+INDEXING|DBMS_SQLQ|OPTIMIZER_REAL_TIME_STATISTICS|DBMS_GOLDENGATE|ENABLE_GOLDENGATE_REPLICATION|COMPRESS[[:space:]]+FOR[[:space:]]+QUERY|COMPRESS[[:space:]]+FOR[[:space:]]+ARCHIVE|PARALLEL\(|PARALLEL_DEGREE|ENABLE[[:space:]]+PARALLEL|PARALLEL[[:space:]]+DML|PARALLEL[[:space:]]+QUERY|DBMS_PARALLEL_EXECUTE|CONNECTION[[:space:]]+MANAGER|DBMS_LIFECYCLE_MANAGEMENT|DBMS_WORKLOAD_REPOSITORY|DBA_HIST_|V\$ACTIVE_SESSION_HISTORY|GV\$ACTIVE_SESSION_HISTORY|DBMS_SQLTUNE|DBMS_ADDM|DBMS_ADVISOR|DBMS_AUTO_SQLTUNE|DBMS_SQLDIAG|DBA_SQLSET|DBMS_SQLSET|V\$SQL_MONITOR|DBMS_SQL_MONITOR|PARTITION[[:space:]]+BY|SUBPARTITION|INMEMORY|ENCRYPT|TABLESPACE[[:space:]]+GROUP|ROW[[:space:]]+STORE[[:space:]]+COMPRESS[[:space:]]+ADVANCED|COMPRESS[[:space:]]+FOR[[:space:]]+OLTP|DBMS_MACADM|DBMS_LBAC|DBMS_RLS|DBMS_REDACT|DBMS_FGA|DBMS_DATAPUMP_ENCRYPT|DBMS_DATAPUMP|DBMS_SCHEDULER|DBMS_JOB|UTL_FILE|UTL_HTTP|UTL_TCP|UTL_SMTP|UTL_INADDR|DBMS_LDAP|DBMS_JAVA'
DESTR='\b(DROP|TRUNCATE|PURGE|MODIFY|RENAME)\b|\bALTER[[:space:]]+TABLE\b.*\bDROP\b|\bDELETE[[:space:]]+FROM\b'
files=(); declare -A seen=(); n=0
for f in "$M"/*.sql; do
  [ -e "$f" ] || die "gap: no migration files in $M"
  b=${f##*/}
  [[ $b =~ ^([0-9]{4})_[a-z0-9_]+\.sql$ ]] || die "name: $b is not NNNN_snake_case.sql"
  v=$((10#${BASH_REMATCH[1]}))
  [ -z "${seen[$v]:-}" ] || die "duplicate: version $v appears twice"
  seen[$v]=1; n=$((n+1))
  [ "$v" -eq "$n" ] || die "gap: expected version $n, found $v ($b)"
  body=$(grep -vE '^[[:space:]]*--' "$f" | sed -E 's/--.*$//' | tr -s '[:space:]' ' ' || true)
  grep -q '/\*' <<<"$body" && die "statements: $b holds a /* block comment */, which the runner does not read; use -- comments"
  semis=${body//[!;]/}
  [ "${#semis}" -eq 1 ] || die "statements: $b must hold exactly one statement ending in ';' (found ${#semis} semicolons)"
  [[ $body == *\; ]] || [[ $body == *\;\  ]] || die "statements: $b must END with the ';'"
  up=${body^^}
  grep -qE "$FORBID" <<<"$up" && die "forbidden: $b holds an account, grant, audit or container statement; those belong to bootstrap/, not to a migration"
  grep -qE "$OPTPACK" <<<"$up" && die "forbidden: $b names an option, pack or package this module refuses (not in the Free edition, or a licensed pack, or a PUBLIC-revoked package)"
  if grep -qE "$DESTR" <<<"$up"; then
    grep -qE '^[[:space:]]*--[[:space:]]*destructive-ack:[[:space:]]*[^[:space:]]' "$f" || die "destructive: $b drops, truncates, purges, modifies, renames or deletes; add a '-- destructive-ack: <reason>' line if that is intended (the recycle bin is not a rollback of a migration: README, Backup)"
  fi
  files+=("$f")
done

printf "SELECT 1 FROM app_meta.schema_migrations WHERE 1 = 0;\nSELECT 'LEDGER_OK' FROM dual;\n" | led | grep -q LEDGER_OK || die "ledger: app_meta.schema_migrations is not readable; run the bootstrap (init.sh) first"
take_lock
dirty=$(printf "SELECT version || '|' || name || '|' || TO_CHAR(started_at,'YYYY-MM-DD\"T\"HH24:MI:SS') FROM app_meta.schema_migrations WHERE state = 'started' ORDER BY version FETCH FIRST 1 ROWS ONLY;\n" | led | grep -E '^[0-9]+\|' || true)
if [ -n "$dirty" ]; then
  IFS='|' read -r dv dn dt <<<"$dirty"
  die "DIRTY: ${dn}.sql (version $dv) was started at $dt and never finished. Its DDL may be partly applied: inspect the schema, make sure the file is safe to run again, then run: bash /bootstrap/migrate.sh repair $dv   and run the migrator again"
fi
declare -A have=(); maxv=0
while IFS='|' read -r v sum; do
  [ -n "$v" ] || continue
  have[$v]=$sum; [ "$v" -le "$maxv" ] || maxv=$v
done < <(printf "SELECT version || '|' || checksum FROM app_meta.schema_migrations WHERE state = 'applied' ORDER BY version;\n" | led | grep -E '^[0-9]+\|' || true)
for ((v=1; v<=maxv; v++)); do
  [ -n "${have[$v]:-}" ] || die "out of order: version $v is missing from the ledger below applied version $maxv"
  [ "$v" -le "$n" ] || die "missing file: version $v is applied but has no file"
  sum=$(sha256sum "${files[$((v-1))]}" | cut -d' ' -f1)
  [ "$sum" = "${have[$v]}" ] || die "checksum: ${files[$((v-1))]##*/} changed after it was applied"
done
applied=0
for ((v=maxv+1; v<=n; v++)); do
  f=${files[$((v-1))]}; b=${f##*/}
  sum=$(sha256sum "$f" | cut -d' ' -f1)
  printf "INSERT INTO app_meta.schema_migrations (version, name, checksum, state) VALUES (%d, '%s', '%s', 'started');\nCOMMIT;\n" "$v" "${b%.sql}" "$sum" | led >/dev/null
  if ! o=$({ printf 'ALTER SESSION SET ddl_lock_timeout = %d;\n' "$DDLWAIT"; cat "$f"; } | mig 2>&1); then
    printf '%s\n' "$o" | tail -n 8 >&2
    die "failed: $b stopped with an error; the ledger keeps version $v as 'started' (dirty) until you resolve it"
  fi
  printf "UPDATE app_meta.schema_migrations SET state = 'applied', applied_at = SYSTIMESTAMP WHERE version = %d;\nCOMMIT;\n" "$v" | led >/dev/null
  echo "applied $b"; applied=$((applied+1))
done
if [ -f /bootstrap/grants.sql ]; then printf '@/bootstrap/grants.sql\n' | mig >/dev/null || die "grants: grants.sql failed"; fi
echo "migrate: $applied applied, $n total"
