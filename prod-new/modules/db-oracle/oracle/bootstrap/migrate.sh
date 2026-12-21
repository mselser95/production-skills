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
# WHO OWNS WHAT: oracle_sql.py is the ONLY parser of a migration file (it splits the statements and refuses what a migration may not hold); bootstrap/Exec.java is the ONLY thing
# that sends them to the server (JDBC `Statement.execute`, one per statement, no client commands exist there); THIS script owns the ledger, the lock, the checksums, DIRTY/repair
# and the exit codes, and it never hands migration text to SQL*Plus. SQL*Plus is used for the module's own trusted scripts (the ledger writes below, grants.sql).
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
# migration statements go through the JDBC executor (java source launch: compiled in memory, no class file, no build tool; the JDK and ojdbc11.jar are the image's own). The
# password is read from the secret file inside Java: it is on no command line and in no environment variable. -Xmx bounds the JVM; egd keeps the TLS-free handshake from blocking.
JAVA_HOME_DIR=${ORACLE_HOME:?ORACLE_HOME is not set}
STMTWAIT=${MIGRATE_STATEMENT_TIMEOUT:-3600}
[[ $STMTWAIT =~ ^[0-9]+$ ]] && [ "$STMTWAIT" -ge 1 ] || { echo "REFUSE: MIGRATE_STATEMENT_TIMEOUT must be a whole number of seconds, at least 1" >&2; exit 1; }
execute() { "$JAVA_HOME_DIR/jdk/bin/java" -Xmx256m -XX:+UseSerialGC -Djava.security.egd=file:/dev/urandom -cp "$JAVA_HOME_DIR/jdbc/lib/ojdbc11.jar" /bootstrap/Exec.java \
  "$ORA_SVC" APP_MIGRATOR "$S/oracle_migrator_password" "$DDLWAIT" "$STMTWAIT"; }
# the module's own grants.sql is trusted (shipped with the module, mounted read-only): it runs through the trusted sqlplus helper
grantcall() { ora app_migrator "$S/oracle_migrator_password"; }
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
files=(); declare -A seen=() frames=(); n=0
for f in "$M"/*.sql; do
  [ -e "$f" ] || die "gap: no migration files in $M"
  b=${f##*/}
  [[ $b =~ ^([0-9]{4})_[a-z0-9_]+\.sql$ ]] || die "name: $b is not NNNN_snake_case.sql"
  v=$((10#${BASH_REMATCH[1]}))
  [ -z "${seen[$v]:-}" ] || die "duplicate: version $v appears twice"
  seen[$v]=1; n=$((n+1))
  [ "$v" -eq "$n" ] || die "gap: expected version $n, found $v ($b)"
  # the ONE SQL reader (oracle_sql.py, shared with the module check): tokenises literals/comments first, splits at code `;`, allowlists the statement start, refuses more than one
  # statement, account/grant/container DDL, refused features and an un-acked destructive statement. Its output is the framing the executor reads. `--no-lint`: the line rules
  # exist for a human pasting the file into SQL*Plus (they run in the module check); the driver does not read lines, so they are not part of this path.
  if ! frames[$n]=$(python3 -I -B /bootstrap/oracle_sql.py statements "$f" --no-lint 2>"${TMPDIR:-/tmp}/reader.$$"); then
    o=$(sed 's/^REFUSE: //' "${TMPDIR:-/tmp}/reader.$$" | paste -sd ';' - | cut -c1-600); rm -f "${TMPDIR:-/tmp}/reader.$$"; die "$b: $o"
  fi
  rm -f "${TMPDIR:-/tmp}/reader.$$"
  files+=("$f")
done

ledchk=$(printf "SELECT 1 FROM app_meta.schema_migrations WHERE 1 = 0;\nSELECT 'LEDGER_OK' FROM dual;\n" | led) && grep -q LEDGER_OK <<<"$ledchk" || die "ledger: app_meta.schema_migrations is not readable; run the bootstrap (init.sh) first"
take_lock
dirty=$(printf "SELECT version || '|' || name || '|' || TO_CHAR(started_at,'YYYY-MM-DD\"T\"HH24:MI:SS') FROM app_meta.schema_migrations WHERE state = 'started' ORDER BY version FETCH FIRST 1 ROWS ONLY;\n" | led | grep -E '^[0-9]+\|' || true)
if [ -n "$dirty" ]; then
  IFS='|' read -r dv dn dt <<<"$dirty"
  die "DIRTY: ${dn}.sql (version $dv) was started at $dt and never finished. The killed runner does NOT stop its statement on the server: FIRST check that none is still running (SELECT sid, serial#, status, sql_id FROM v\$session WHERE username = 'APP_MIGRATOR';) and wait for it or end it; THEN inspect the schema, make sure the file is safe to run again, and run: bash /bootstrap/migrate.sh repair $dv   and run the migrator again"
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
  rc=0; o=$(printf '%s\n' "${frames[$v]}" | execute 2>&1) || rc=$?
  if [ "$rc" -ne 0 ]; then
    printf '%s\n' "$o" | tail -n 8 >&2
    # Exec.java exit codes (its header): 2 = refused input, 3 = could not connect: NOTHING of the migration ran, so the `started` row would be a false DIRTY; it is removed (only this
    # version's started row). 1 = a statement failed or the connection broke while one ran, and any other code (killed or crashed JVM) = unknown: the row STAYS (dirty) for an operator.
    if [ "$rc" -eq 2 ] || [ "$rc" -eq 3 ]; then
      cleared=$(printf "set serveroutput on\nBEGIN DELETE FROM app_meta.schema_migrations WHERE version = %d AND state = 'started'; DBMS_OUTPUT.PUT_LINE('DELETED=' || SQL%%ROWCOUNT); COMMIT; END;\n/\n" "$v" | led | grep -o 'DELETED=[0-9]*' | tail -n 1) || cleared=""
      [ "$cleared" = "DELETED=1" ] || die "failed: $b did not run (executor exit $rc) but its 'started' row could not be removed: the ledger keeps version $v as 'started' (dirty); check it and run repair $v"
      why="refused input"; [ "$rc" -ne 3 ] || why="could not connect"
      die "failed: $b did not run (executor exit $rc: $why); nothing was executed and the ledger holds no row for version $v"
    fi
    die "failed: $b stopped with an error (executor exit $rc); the ledger keeps version $v as 'started' (dirty) until you resolve it"
  fi
  printf "UPDATE app_meta.schema_migrations SET state = 'applied', applied_at = SYSTIMESTAMP WHERE version = %d;\nCOMMIT;\n" "$v" | led >/dev/null
  echo "applied $b"; applied=$((applied+1))
done
if [ -f /bootstrap/grants.sql ]; then grantcall </bootstrap/grants.sql >/dev/null || die "grants: grants.sql failed"; fi
echo "migrate: $applied applied, $n total"
