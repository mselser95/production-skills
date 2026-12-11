#!/usr/bin/env bash
# sqlserver-live-mutants.sh - MANUAL lane, needs Docker and ACCEPT_EULA=Y, not in CI (a live run is minutes under emulation; one stack at a time). The live
# script's own mutation proof: it runs scripts/sqlserver-live.sh once on an UNMUTATED copy of the unit (the control must be green), then once per breakage of a
# copy (SQLSERVER_MUT_DIR); every breakage must turn the live run RED, and a mutation that changes nothing is a failure. Each run has a timeout.
# MUT_ONLY="part;part" runs the control plus the mutants whose name contains one of the parts.
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/sqlmut.XXXXXX"); trap 'case $W in */sqlmut.*) rm -rf -- "$W";; esac' EXIT
ok=0; bad=0
RUN_TIMEOUT=${MUT_RUN_TIMEOUT:-1700}
fresh() { rm -rf -- "${W:?}/u"; mkdir -p "$W/u"; tar -C "$MOD/sqlserver" --exclude='secrets/mssql_*_password' --exclude='secrets/mssql_ca' -cf - . | tar -C "$W/u" -xf -; }
sub() { local f=$W/u/$1 old=$2 new=$3 s t; s=$(<"$f"); [[ $s == *"$old"* ]] || { echo "anchor not found in $1: $old" >&2; return 1; }; t=${s/"$old"/$new}; [ "$s" != "$t" ] || return 1; printf '%s\n' "$t" >"$f"; }
run() { SQLSERVER_MUT_SKIP=${MUT_SKIP:-} SQLSERVER_MUT_DIR=$W/u timeout "$RUN_TIMEOUT" bash "$MOD/scripts/sqlserver-live.sh" >"$W/out.txt" 2>&1; }
fresh; if run; then echo "ok   control: unmutated copy is green ($(grep -c '^PASS' "$W/out.txt") PASS)"; ok=$((ok+1)); else echo "FAIL control is not green"; grep -v 'spid|Logon' "$W/out.txt" | tail -8; exit 1; fi
selected() { [ -z "${MUT_ONLY:-}" ] && return 0; local x; IFS=";" read -ra parts <<<"$MUT_ONLY"; for x in ${parts[@]+"${parts[@]}"}; do [[ $1 == *"$x"* ]] && return 0; done; return 1; }
mutant() { local name=$1 expect=$2; shift 2; selected "$name" || return 0; MUT_SKIP=; [ "$name" = "app role granted CREATE TABLE" ] && MUT_SKIP=grants; fresh; if ! "$@"; then echo "FAIL $name: mutation not applied"; bad=$((bad+1)); return; fi
  if run; then echo "FAIL $name: live run stayed GREEN"; bad=$((bad+1));
  elif ! grep -q "^FAIL.*$expect" "$W/out.txt"; then echo "FAIL $name: RED, but not on the expected observation ($expect)"; bad=$((bad+1));
  else echo "ok   $name -> RED on '$expect' ($(grep -c '^FAIL' "$W/out.txt") FAIL lines)"; ok=$((ok+1)); fi; }
# the server stays healthy with tlsprotocols = 1.1 and the pinned probe then finds the TLS 1.1 handshake SUCCEEDING where the pinned config refuses it
mutant "TLS 1.1 allowed" "TLS 1.1 is refused" sub conf/mssql.conf 'tlsprotocols = 1.2' 'tlsprotocols = 1.1'
mutant "read-only role granted INSERT" "app_ro cannot write" sub bootstrap/30-roles.sql 'GRANT SELECT ON SCHEMA::app TO r_app_ro;' 'GRANT SELECT, INSERT ON SCHEMA::app TO r_app_ro;'
mutant "migrator granted UPDATE on the ledger" "app_migrator cannot drop or alter the ledger" sub bootstrap/30-roles.sql 'GRANT SELECT, INSERT ON OBJECT::migrations.ledger TO r_migrator;' 'GRANT SELECT, INSERT, UPDATE ON OBJECT::migrations.ledger TO r_migrator;'
mutant "app role granted CREATE TABLE" "app_rw cannot create a table" sub bootstrap/30-roles.sql 'GRANT SELECT ON SCHEMA::app TO r_app_ro;' 'GRANT SELECT ON SCHEMA::app TO r_app_ro;
GRANT CREATE TABLE TO r_app_rw;
GRANT ALTER ON SCHEMA::app TO r_app_rw;'
mutant "app_rw made db_owner" "grants equal the pinned table" sub bootstrap/30-roles.sql 'ALTER ROLE r_app_rw ADD MEMBER app_rw;' 'ALTER ROLE db_owner ADD MEMBER app_rw;'
mutant "backup user can read tables" "app_backup cannot read tables" sub bootstrap/30-roles.sql 'ALTER ROLE db_backupoperator ADD MEMBER app_backup;' 'ALTER ROLE db_backupoperator ADD MEMBER app_backup;
ALTER ROLE db_datareader ADD MEMBER app_backup;'
mutant "monitor granted CONTROL SERVER" "monitor" sub bootstrap/10-server.sql 'GRANT VIEW SERVER STATE TO monitor;' 'GRANT VIEW SERVER STATE, CONTROL SERVER TO monitor;'
mutant "monitor given an msdb role" "monitor's msdb grant" sub bootstrap/15-msdb.sql 'GRANT SELECT ON OBJECT::dbo.backupset TO monitor;' 'GRANT SELECT ON OBJECT::dbo.backupset TO monitor;
ALTER ROLE db_datareader ADD MEMBER monitor;'
mutant "sa left enabled" "sa is disabled" sub bootstrap/10-server.sql 'ALTER LOGIN sa DISABLE;' 'ALTER LOGIN sa ENABLE;'
mutant "READ_COMMITTED_SNAPSHOT off" "settings.table" sub bootstrap/20-database.sql 'SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE' 'SET READ_COMMITTED_SNAPSHOT OFF WITH ROLLBACK IMMEDIATE'
mutant "auto-shrink on" "settings.table" sub bootstrap/20-database.sql 'SET AUTO_SHRINK OFF' 'SET AUTO_SHRINK ON'
mutant "Query Store off" "settings.table" sub bootstrap/20-database.sql 'QUERY_STORE = ON (OPERATION_MODE = READ_WRITE, QUERY_CAPTURE_MODE = AUTO, MAX_STORAGE_SIZE_MB = 256, CLEANUP_POLICY = (STALE_QUERY_THRESHOLD_DAYS = 30))' 'QUERY_STORE = OFF'
mutant "trustworthy on" "settings.table" sub bootstrap/20-database.sql 'SET TRUSTWORTHY OFF' 'SET TRUSTWORTHY ON'
# with no -b the client keeps going after an error: every normal migration still applies (bootstrap passes) and the half-applied migration probe sees success
mutant "client does not stop on error" "halfway" sub bootstrap/sql.sh ' -b -W' ' -W'
echo "$ok ok, $bad failed"; [ "$bad" -eq 0 ]
