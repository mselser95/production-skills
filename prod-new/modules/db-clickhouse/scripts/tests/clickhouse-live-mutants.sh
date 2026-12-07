#!/usr/bin/env bash
# clickhouse-live-mutants.sh - MANUAL lane, needs Docker, not in CI (about 10 minutes, one stack at a time). The live script's own mutation proof: it
# runs scripts/clickhouse-live.sh once on an UNMUTATED copy of the unit (the control must be green), then once per breakage of a copy
# (CHMUT_DIR), and every breakage must turn the live run RED. A mutation that changes nothing is a failure.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
W=$(mktemp -d "${TMPDIR:-/tmp}/chmut.XXXXXX"); trap 'case $W in */chmut.*) rm -rf -- "$W";; esac' EXIT
ok=0; bad=0
fresh() { rm -rf -- "${W:?}/u"; mkdir -p "$W/u"; tar -C "$MOD/clickhouse" --exclude='secrets/ch_*' -cf - . | tar -C "$W/u" -xf -; }
sub() { local f=$W/u/$1 old=$2 new=$3 s t; s=$(<"$f"); [[ $s == *"$old"* ]] || { echo "anchor not found in $1: $old" >&2; return 1; }; t=${s/"$old"/"$new"}; [ "$s" != "$t" ] || return 1; printf '%s\n' "$t" >"$f"; }
run() { CHMUT_DIR=$W/u bash "$MOD/scripts/clickhouse-live.sh" >"$W/out.txt" 2>&1; }
fresh; if run; then echo "ok   control: unmutated copy is green ($(grep -c '^PASS' "$W/out.txt") PASS)"; ok=$((ok+1)); else echo "FAIL control is not green"; tail -5 "$W/out.txt"; exit 1; fi
mutant() { local name=$1; shift; fresh; if ! "$@"; then echo "FAIL $name: mutation not applied"; bad=$((bad+1)); return; fi
  if run; then echo "FAIL $name: live run stayed GREEN"; bad=$((bad+1)); else echo "ok   $name -> RED ($(grep -c '^FAIL' "$W/out.txt") FAIL lines)"; ok=$((ok+1)); fi; }
mutant "plaintext tcp_port re-enabled" sub conf/config.d/10-hardening.xml '<tcp_port remove="1"/>' '<tcp_port>9000</tcp_port>'
mutant "read-only role granted INSERT" sub bootstrap/10-roles.sql 'GRANT SELECT ON app.* TO r_app_ro;' 'GRANT SELECT, INSERT ON app.* TO r_app_ro;'
mutant "migrator granted DROP TABLE" sub bootstrap/10-roles.sql 'ALTER TTL, SELECT, INSERT ON app.* TO r_migrator;' 'ALTER TTL, DROP TABLE, SELECT, INSERT ON app.* TO r_migrator;'
mutant "projection dropped" sub migrations/0001_events.sql '    PROJECTION by_user (SELECT * ORDER BY user_id, event_time),' ''
mutant "skip index replaced" sub migrations/0001_events.sql 'INDEX idx_session session_id TYPE bloom_filter(0.01) GRANULARITY 4' 'INDEX idx_other amount TYPE minmax GRANULARITY 4'
mutant "passwordless accounts allowed" sub conf/config.d/10-hardening.xml '<allow_no_password>0</allow_no_password>' '<allow_no_password>1</allow_no_password>'
mutant "setting changed in config only" sub conf/config.d/10-hardening.xml '<parts_to_throw_insert>300</parts_to_throw_insert>' '<parts_to_throw_insert>3000</parts_to_throw_insert>'
mutant "default profile loses readonly" sub conf/users.d/10-users.xml '<readonly>1</readonly>' '<readonly>0</readonly>'
echo "$ok ok, $bad failed"; [ "$bad" -eq 0 ]
