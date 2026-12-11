#!/usr/bin/env bash
# clickhouse-live-mutants.sh - MANUAL lane, needs Docker, not in CI (about 10 minutes, one stack at a time). The live script's own mutation proof: it
# runs scripts/clickhouse-live.sh once on an UNMUTATED copy of the unit (the control must be green), then once per breakage of a copy
# (CHMUT_DIR), and every breakage must turn the live run RED. A mutation that changes nothing is a failure.
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/chmut.XXXXXX"); trap 'case $W in */chmut.*) rm -rf -- "$W";; esac' EXIT
ok=0; bad=0
fresh() { rm -rf -- "${W:?}/u"; mkdir -p "$W/u"; tar -C "$MOD/clickhouse" --exclude='secrets/ch_*' -cf - . | tar -C "$W/u" -xf -; }
# sub1_ <text> <old> <new>: REPLY = text with the first literal old replaced (unchanged when old is empty or absent). bash 3.2's ${t/"old"/new} costs ~13 s on a 19 KB text under a UTF-8 locale; prefix/suffix cuts do not.
sub1_() { if [ -n "$2" ] && case $1 in *"$2"*) true;; *) false;; esac; then REPLY=${1%%"$2"*}$3${1#*"$2"}; else REPLY=$1; fi; }
sub() { local f=$W/u/$1 old=$2 new=$3 s t; s=$(<"$f"); [[ $s == *"$old"* ]] || { echo "anchor not found in $1: $old" >&2; return 1; }; sub1_ "$s" "$old" "$new"; t=$REPLY; [ "$s" != "$t" ] || return 1; printf '%s\n' "$t" >"$f"; }
run() { CHMUT_DIR=$W/u bash "$MOD/scripts/clickhouse-live.sh" >"$W/out.txt" 2>&1; }
fresh; if run; then echo "ok   control: unmutated copy is green ($(grep -c '^PASS' "$W/out.txt") PASS)"; ok=$((ok+1)); else echo "FAIL control is not green"; tail -5 "$W/out.txt"; exit 1; fi
mutant() { local name=$1; shift; fresh; if ! "$@"; then echo "FAIL $name: mutation not applied"; bad=$((bad+1)); return; fi
  if run; then echo "FAIL $name: live run stayed GREEN"; bad=$((bad+1)); else echo "ok   $name -> RED ($(grep -c '^FAIL' "$W/out.txt") FAIL lines)"; ok=$((ok+1)); fi; }
mutant "plaintext tcp_port re-enabled" sub conf/config.d/10-hardening.xml '<tcp_port remove="1"/>' '<tcp_port>9000</tcp_port>'
mutant "read-only role granted INSERT" sub bootstrap/10-roles.sql 'GRANT SELECT ON app.* TO r_app_ro;' 'GRANT SELECT, INSERT ON app.* TO r_app_ro;'
mutant "migrator granted DROP TABLE" sub bootstrap/10-roles.sql 'ALTER COMMENT COLUMN, SELECT, INSERT ON app.* TO r_migrator;' 'ALTER COMMENT COLUMN, DROP TABLE, SELECT, INSERT ON app.* TO r_migrator;'
mutant "projection dropped" sub migrations/0001_events.sql '    PROJECTION by_user (SELECT * ORDER BY user_id, event_time),' ''
mutant "skip index replaced" sub migrations/0001_events.sql 'INDEX idx_session session_id TYPE bloom_filter(0.01) GRANULARITY 4' 'INDEX idx_other amount TYPE minmax GRANULARITY 4'
mutant "passwordless accounts allowed" sub conf/config.d/10-hardening.xml '<allow_no_password>0</allow_no_password>' '<allow_no_password>1</allow_no_password>'
mutant "setting changed in config only" sub conf/config.d/10-hardening.xml '<parts_to_throw_insert>300</parts_to_throw_insert>' '<parts_to_throw_insert>3000</parts_to_throw_insert>'
mutant "default profile loses readonly" sub conf/users.d/10-users.xml '<readonly>1</readonly>' '<readonly>0</readonly>'
mutant "migrator regains ALTER TTL" sub bootstrap/10-roles.sql 'ALTER COMMENT COLUMN, SELECT, INSERT ON app.* TO r_migrator;' 'ALTER COMMENT COLUMN, ALTER TTL, SELECT, INSERT ON app.* TO r_migrator;'
mutant "profile MAX removed (app_rw_p)" sub bootstrap/10-roles.sql 'max_execution_time = 30 MAX 30, async_insert' 'max_execution_time = 30, async_insert'
mutant "monitor granted the rollup table" sub bootstrap/10-roles.sql 'GRANT SELECT ON system.metrics TO r_monitor;' 'GRANT SELECT ON system.metrics TO r_monitor;
GRANT SELECT ON app.events_hourly TO r_monitor;'
mutant "admin login broken for the probes" sub bootstrap/sql.sh 'ch_admin) pwf=/run/secrets/ch_admin_password;;' 'ch_admin) pwf=/run/secrets/ch_monitor_password;;'
mutant "quota deleted" sub bootstrap/10-roles.sql 'CREATE QUOTA OR REPLACE q_app_ro FOR INTERVAL 1 hour MAX queries = 100000, errors = 1000, read_rows = 10000000000, execution_time = 3600 TO app_ro;' ''
mutant "classifier: second-MV rule neutered" sub bootstrap/migration_policy.py 'if len(fs) > 1: fail("SCHEMA"' 'if False: fail("SCHEMA"'
mutant "classifier: guard/table equality neutered" sub bootstrap/migration_policy.py 'if len(gms) != 1 or gms[0].lower() != tn:' 'if False:'
# shellcheck disable=SC2016  # the anchor is literal text of migrate.sh
mutant "runner: verdict file listing check neutered" sub bootstrap/migrate.sh '[ "${vnames[*]-}" = "${names[*]}" ] &&' 'true &&'
echo "$ok ok, $bad failed"; [ "$bad" -eq 0 ]
