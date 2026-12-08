#!/usr/bin/env bash
# backup.sh export | drill - logical backup with Data Pump, inside the server container (the only backup the Free edition's terms let a template prove:
# parallel Data Pump, RMAN table recovery, unused-block compression, TSPITR and Flashback Transaction are NOT in Free; RMAN itself and Flashback Database
# are, and are not exercised here: README, Not proven).
#   export  writes app_<UTC>.dmp / .log for the application schema into the module's directory object APP_DUMP_DIR (default /backup), as the OWNER
#           account (a schema owner may export its own schema; no DATAPUMP_EXP_FULL_DATABASE role and its privileges are needed), PARALLEL=1,
#           no COMPRESSION (Advanced Compression is a separate option; COMPRESSION=METADATA_ONLY would be free but buys nothing).
#   drill   restore proof on a SCRATCH schema this script creates: CTAS the app tables into DRILL_<8 hex>, record counts and a row checksum, export it,
#           DROP the scratch schema, IMPORT it, compare counts and checksum, DROP it again. It prints `drill: PASS ...` ONLY when every table has
#           rows and the before and after rows are identical; anything else prints `drill: FAIL ...` and exits 1.
# NEVER-DROP RULE: the only DROP USER in this module's scripts is drop_scratch(), which refuses unless the name matches ^DRILL_[0-9A-F]{8}$ AND the
# account carries the profile APP_DRILL_PROFILE that only this script gives. It cannot drop APP_MIGRATOR, a PDB, or anyone else's schema.
set -euo pipefail
# shellcheck source=/dev/null
. /bootstrap/lib.sh
S=${SECRETS_DIR:-/run/secrets}
DUMP=${DUMP_DIR:-/backup}
TS=$(date -u +%Y%m%dT%H%M%SZ)
PF=$(mktemp "${TMPDIR:-/tmp}/dp.XXXXXX"); chmod 0600 "$PF"
trap 'rm -f "$PF"' EXIT
LASTDP=""
die() { echo "REFUSE: $*" >&2; [ -z "$LASTDP" ] || printf '%s\n' "$LASTDP" | tail -n 15 >&2; exit 1; }
# dp TOOL USER PWFILE ARGS...: expdp/impdp with the login in a mode-0600 parameter file (never argv); the log is filtered for the secret
dp() {
  local tool=$1 u=$2 pf=$3 pw out rc; shift 3
  pw=$(read_secret "$pf") || return 1
  if [ "$u" = sys ]; then { printf 'userid="sys/%s@//%s as sysdba"\n' "$pw" "$ORA_SVC"; printf '%s\n' "$@"; } >"$PF"
  else { printf 'userid=%s/"%s"@//%s\n' "$u" "$pw" "$ORA_SVC"; printf '%s\n' "$@"; } >"$PF"; fi
  out=$("$tool" parfile="$PF" 2>&1); rc=$?
  : >"$PF"
  LASTDP=${out//"$pw"/<redacted>}
  [ "$rc" -eq 0 ] || return 1
  if grep -qE '^ORA-' <<<"$out"; then return 1; fi
  grep -qE 'successfully completed' <<<"$out"
}
case ${1:-} in
  export)
    dp expdp app_migrator "$S/oracle_migrator_password" "schemas=APP_MIGRATOR" "directory=APP_DUMP_DIR" "dumpfile=app_$TS.dmp" "logfile=app_$TS.log" "parallel=1" || die "expdp failed"
    echo "export: $DUMP/app_$TS.dmp"
    ;;
  drill)
    N=DRILL_$(od -An -N4 -tx1 /dev/urandom | tr -d ' \n' | tr a-f A-F)
    [[ $N =~ ^DRILL_[0-9A-F]{8}$ ]] || die "internal: scratch name $N"
    printf "BEGIN EXECUTE IMMEDIATE 'CREATE PROFILE app_drill_profile LIMIT SESSIONS_PER_USER 2'; EXCEPTION WHEN OTHERS THEN IF SQLCODE != -2379 THEN RAISE; END IF; END;\n/\n" | ora_sys >/dev/null
    drop_scratch() { # the only user drop in this module's scripts
      printf "DECLARE v_n NUMBER; BEGIN SELECT COUNT(*) INTO v_n FROM dba_users WHERE username = '%s' AND profile = 'APP_DRILL_PROFILE' AND REGEXP_LIKE(username, '^DRILL_[0-9A-F]{8}\$'); IF v_n = 1 THEN EXECUTE IMMEDIATE 'DROP USER %s CASCADE'; ELSIF v_n > 1 THEN RAISE_APPLICATION_ERROR(-20001, 'refusing to drop'); END IF; END;\n/\n" "$N" "$N" | ora_sys >/dev/null
    }
    trap 'drop_scratch >/dev/null 2>&1 || true; rm -f "$PF"' EXIT
    printf "CREATE USER %s NO AUTHENTICATION DEFAULT TABLESPACE app_data TEMPORARY TABLESPACE temp QUOTA 500M ON app_data PROFILE app_drill_profile;\n" "$N" | ora_sys >/dev/null
    for t in customers orders order_items; do printf 'CREATE TABLE %s.%s AS SELECT * FROM app_migrator.%s;\n' "$N" "$t" "$t" | ora_sys >/dev/null; done
    sums() { printf "SELECT 'customers|' || COUNT(*) || '|' || NVL(SUM(ORA_HASH(id||'|'||email||'|'||name||'|'||TO_CHAR(created_at,'YYYYMMDDHH24MISSFF6'))),0) FROM %s.customers;\nSELECT 'orders|' || COUNT(*) || '|' || NVL(SUM(ORA_HASH(id||'|'||customer_id||'|'||status||'|'||total)),0) FROM %s.orders;\nSELECT 'order_items|' || COUNT(*) || '|' || NVL(SUM(ORA_HASH(order_id||'|'||line_no||'|'||sku||'|'||quantity||'|'||unit_price)),0) FROM %s.order_items;\n" "$1" "$1" "$1" | ora_sys | grep -E '^(customers|orders|order_items)\|'; }
    before=$(sums "$N")
    [ "$(wc -l <<<"$before")" -eq 3 ] || die "drill: could not read the scratch tables"
    while IFS='|' read -r t c _; do [ "${c:-0}" -gt 0 ] || die "drill: table $t is empty, the proof would be vacuous (load rows first)"; done <<<"$before"
    dp expdp sys "$S/oracle_pwd" "schemas=$N" "directory=APP_DUMP_DIR" "dumpfile=${N}_$TS.dmp" "logfile=${N}_exp_$TS.log" "parallel=1" >/dev/null || die "drill: expdp failed"
    drop_scratch
    gone=$(printf "SELECT 'N=' || COUNT(*) FROM dba_users WHERE username = '%s';\n" "$N" | ora_sys | grep -o 'N=[0-9]*')
    [ "$gone" = "N=0" ] || die "drill: the scratch schema was not dropped ($gone)"
    dp impdp sys "$S/oracle_pwd" "schemas=$N" "directory=APP_DUMP_DIR" "dumpfile=${N}_$TS.dmp" "logfile=${N}_imp_$TS.log" "parallel=1" >/dev/null || die "drill: impdp failed"
    after=$(sums "$N")
    drop_scratch
    rm -f "$DUMP/${N}_$TS.dmp" "$DUMP/${N}_exp_$TS.log" "$DUMP/${N}_imp_$TS.log" 2>/dev/null || true
    if [ "$before" = "$after" ]; then echo "drill: PASS $(tr '\n' ' ' <<<"$before")"; else echo "drill: FAIL before=[$(tr '\n' ' ' <<<"$before")] after=[$(tr '\n' ' ' <<<"$after")]" >&2; exit 1; fi
    ;;
  *) die "usage: backup.sh export | drill";;
esac
