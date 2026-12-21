#!/usr/bin/env bash
# backup.sh export | restore DUMPFILE | drop-scratch NAME | drill - logical backup with Data Pump, inside the server container (the only backup the Free edition's terms
# let a template prove: parallel Data Pump, RMAN table recovery, unused-block compression, TSPITR and Flashback Transaction are NOT in Free; RMAN itself and Flashback
# Database are, and are not exercised here: README, Not proven).
#   export        writes app_<UTC>.dmp / .log for the application schema into the directory object APP_DUMP_DIR (default /backup), as the OWNER account (a schema
#                 owner may export its own schema: no DATAPUMP_EXP_FULL_DATABASE role), PARALLEL=1, no compression option. FLASHBACK_SCN makes the whole dump ONE
#                 single moment: without it each table is read at its own moment and a dump taken under writes can hold an order without its lines (measured:
#                 ORA-02298 on import). The SCN is the CURRENT one (DBMS_FLASHBACK.GET_SYSTEM_CHANGE_NUMBER: one EXECUTE grant to the owner, 10-roles.sql).
#                 FLASHBACK_TIME=SYSTIMESTAMP was tried first and is WRONG for a drill: the time-to-SCN mapping is about 3 s coarse, so commits of the last seconds were
#                 missing (the restored orders table was empty). The undo must still cover the export (undo_retention 900 s).
#   restore FILE  imports the dump FILE (a name in APP_DUMP_DIR) into a NEW scratch schema DRILL_<8 hex> (profile APP_DRILL_PROFILE) with REMAP_SCHEMA, as SYS by
#                 OS authentication inside the container (no password); prints `restore: scratch=DRILL_xxxxxxxx`. It never imports over APP_MIGRATOR.
#   drop-scratch  drops one scratch schema this script made (the guard below), nothing else.
#   drill         the restore proof: baseline counts + a row checksum of the live tables, the REAL `export`, `restore` of that dump into a scratch schema, the same counts
#                 and checksum on the scratch schema, drop. It prints `drill: PASS ...` ONLY when every table has rows and before equals after.
# NEVER-DROP RULE: the only DROP USER in this module's scripts is drop_scratch(), which refuses unless the name matches ^DRILL_[0-9A-F]{8}$ AND the account carries
# the profile APP_DRILL_PROFILE that only this script gives. It cannot drop APP_MIGRATOR, a PDB, or anyone else's schema.
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
S=${SECRETS_DIR:-/run/secrets}
DUMP=${DUMP_DIR:-/backup}
TS=$(date -u +%Y%m%dT%H%M%SZ)
PF=$(umask 077; mktemp "${ORA_RUNDIR:-/run/ora}/dp.XXXXXX")   # tmpfs: the parameter file holds a password
trap 'rm -f "$PF"' EXIT
LASTDP=""
die() { echo "REFUSE: $*" >&2; [ -z "$LASTDP" ] || printf '%s\n' "$LASTDP" | tail -n 15 >&2; exit 1; }
# dp TOOL USER PWFILE ARGS...: expdp/impdp with the login in a mode-0600 parameter file (never argv). USER `os` is `/ as sysdba` with ORACLE_PDB_SID: OS
# authentication, no password anywhere.
dp() {
  local tool=$1 u=$2 pf=$3 pw="" out rc; shift 3
  if [ "$u" = os ]; then printf 'userid="/ as sysdba"\n' >"$PF"
  else pw=$(read_secret "$pf") || return 1; printf 'userid=%s/"%s"@//%s\n' "$u" "$pw" "$ORA_SVC" >"$PF"; fi
  printf '%s\n' "$@" >>"$PF"
  out=$(ORACLE_PDB_SID=$ORA_PDB "$tool" parfile="$PF" 2>&1); rc=$?
  : >"$PF"
  LASTDP=$out; [ -z "$pw" ] || LASTDP=${out//"$pw"/<redacted>}
  [ "$rc" -eq 0 ] || return 1
  if grep -qE '^ORA-' <<<"$out"; then return 1; fi
  if grep -qE 'successfully completed' <<<"$out"; then return 0; fi
  return 1
}
drop_scratch() { # the only user drop in this module's scripts
  local n=$1
  [[ $n =~ ^DRILL_[0-9A-F]{8}$ ]] || die "drop-scratch: $n is not a scratch name"
  printf "DECLARE v_n NUMBER; BEGIN SELECT COUNT(*) INTO v_n FROM dba_users WHERE username = '%s' AND profile = 'APP_DRILL_PROFILE' AND REGEXP_LIKE(username, '^DRILL_[0-9A-F]{8}\$'); IF v_n = 1 THEN EXECUTE IMMEDIATE 'DROP USER %s CASCADE'; ELSIF v_n > 1 THEN RAISE_APPLICATION_ERROR(-20001, 'refusing to drop'); END IF; END;\n/\n" "$n" "$n" | ora_sys >/dev/null
}
new_scratch() {
  local n; n=DRILL_$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n' | tr a-f A-F)
  [[ $n =~ ^DRILL_[0-9A-F]{8}$ ]] || die "internal: scratch name $n"
  printf "BEGIN EXECUTE IMMEDIATE 'CREATE PROFILE app_drill_profile LIMIT SESSIONS_PER_USER 2'; EXCEPTION WHEN OTHERS THEN IF SQLCODE != -2379 THEN RAISE; END IF; END;\n/\n" | ora_sys >/dev/null
  printf "CREATE USER %s NO AUTHENTICATION DEFAULT TABLESPACE app_data TEMPORARY TABLESPACE temp QUOTA 500M ON app_data PROFILE app_drill_profile;\n" "$n" | ora_sys >/dev/null
  printf '%s' "$n"
}
sums() { printf "SELECT 'customers|' || COUNT(*) || '|' || NVL(SUM(ORA_HASH(id||'|'||email||'|'||name||'|'||TO_CHAR(created_at,'YYYYMMDDHH24MISSFF6'))),0) FROM %s.customers;\nSELECT 'orders|' || COUNT(*) || '|' || NVL(SUM(ORA_HASH(id||'|'||customer_id||'|'||status||'|'||total)),0) FROM %s.orders;\nSELECT 'order_items|' || COUNT(*) || '|' || NVL(SUM(ORA_HASH(order_id||'|'||line_no||'|'||sku||'|'||quantity||'|'||unit_price)),0) FROM %s.order_items;\n" "$1" "$1" "$1" | ora_sys | grep -E '^(customers|orders|order_items)\|'; }
do_export() {
  local scn
  scn=$(printf 'select dbms_flashback.get_system_change_number from dual;\n' | ora app_migrator "$S/oracle_migrator_password" | tr -d ' \t' | tail -n 1)
  [[ $scn =~ ^[0-9]+$ ]] || die "export: could not read the current SCN ($scn)"
  dp expdp app_migrator "$S/oracle_migrator_password" "schemas=APP_MIGRATOR" "directory=APP_DUMP_DIR" "dumpfile=app_$TS.dmp" "logfile=app_$TS.log" "parallel=1" "flashback_scn=$scn" || die "expdp failed"
  echo "export: $DUMP/app_$TS.dmp"
}
do_restore() { # FILE -> prints the scratch name on the last line `restore: scratch=NAME`
  local f=$1 n
  [[ $f =~ ^[A-Za-z0-9_.-]+\.dmp$ ]] || die "restore: the dump name must be a plain file name ending .dmp"
  [ -f "$DUMP/$f" ] || die "restore: $DUMP/$f does not exist"
  n=$(new_scratch)
  if ! dp impdp os - "remap_schema=APP_MIGRATOR:$n" "directory=APP_DUMP_DIR" "dumpfile=$f" "logfile=imp_${n}_$TS.log" "parallel=1" "table_exists_action=replace"; then drop_scratch "$n" || true; die "impdp failed"; fi
  echo "restore: scratch=$n"
}
case ${1:-} in
  export) do_export;;
  restore) [ "$#" -eq 2 ] || die "usage: backup.sh restore FILE.dmp"; do_restore "$2";;
  drop-scratch) [ "$#" -eq 2 ] || die "usage: backup.sh drop-scratch NAME"; drop_scratch "$2"; echo "drop-scratch: $2 gone";;
  drill)
    before=$(sums APP_MIGRATOR)
    [ "$(wc -l <<<"$before")" -eq 3 ] || die "drill: could not read the live tables"
    while IFS='|' read -r t c _; do [ "${c:-0}" -gt 0 ] || die "drill: table $t is empty, the proof would be vacuous (load rows first)"; done <<<"$before"
    exp=$(do_export) || exit 1
    f=${exp##*/}
    rest=$(do_restore "$f") || exit 1
    N=${rest##*scratch=}
    trap 'drop_scratch "$N" >/dev/null 2>&1 || true; rm -f "$PF"' EXIT
    after=$(sums "$N")
    drop_scratch "$N"
    gone=$(printf "SELECT 'N=' || COUNT(*) FROM dba_users WHERE username = '%s';\n" "$N" | ora_sys | grep -o 'N=[0-9]*')
    [ "$gone" = "N=0" ] || die "drill: the scratch schema was not dropped ($gone)"
    rm -f "$DUMP/$f" "$DUMP/${f%.dmp}.log" "$DUMP/imp_${N}_$TS.log" 2>/dev/null || true
    if [ "$before" = "$after" ]; then echo "drill: PASS $(tr '\n' ' ' <<<"$before")"; else echo "drill: FAIL before=[$(tr '\n' ' ' <<<"$before")] after=[$(tr '\n' ' ' <<<"$after")]" >&2; exit 1; fi
    ;;
  *) die "usage: backup.sh export | restore FILE | drop-scratch NAME | drill";;
esac
