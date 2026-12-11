#!/usr/bin/env bash
# mysql-live-mutants.sh - MANUAL / LIVE lane (needs Docker; NOT run in CI, not part of mysql-selftest.sh).
# Proves the live script can go red: it breaks a temp copy of the module five ways, one at a time, runs scripts/mysql-live.sh
# from that copy (its own compose project, `<prefix>m1`..`m5`) and asserts the run FAILS and names the expected step.
#   bash scripts/tests/mysql-live-mutants.sh [PROJECT_PREFIX]      (default prefix: mysqlmut$$)
# (With the server option off a plaintext client is still refused by the per-account REQUIRE SSL: the live run catches the option itself at "setting require_secure_transport" (the settings.table read-back).)
# Sequential on purpose: one stack at a time. Each live run takes about a minute. Prints `N ok, M failed`; exit 1 on any failure.
# shellcheck disable=SC2016  # the mutations are single-quoted on purpose: they are eval-ed inside the temp copy
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
PFX=${1:-mysqlmut$$}
T=$(mktemp -d "${TMPDIR:-/tmp}/mysql-live-mutants.XXXXXX"); trap 'rm -rf "$T"' EXIT
sub() { local f=$1 old=$2 new=$3 s t; s=$(<"$f")
  [[ $s == *"$old"* ]] || { echo "mutation anchor not found in $f: $old" >&2; return 1; }
  t=${s/"$old"/$new}; [ "$s" != "$t" ] || { echo "mutation changed nothing in $f" >&2; return 1; }
  printf '%s\n' "$t" > "$f"; }
ok=0; bad=0; i=0
# live_mut NAME EXPECTED_FAIL_LINE 'mutation (run inside the temp copy)'
live_mut() {
  local name=$1 expect=$2 cmd=$3 out rc
  i=$((i+1)); rm -rf "$T/m"; mkdir -p "$T/m"; cp -R "$MOD/." "$T/m/"
  if ! (cd "$T/m" && eval "$cmd") 2>"$T/err"; then echo "FAIL $name: mutation did not apply: $(head -c 150 "$T/err")"; bad=$((bad+1)); return; fi
  if diff -rq "$MOD" "$T/m" >/dev/null 2>&1; then echo "FAIL $name: mutation left the tree identical"; bad=$((bad+1)); return; fi
  out=$(LIVE_PROJECT="${PFX}m$i" bash "$T/m/scripts/mysql-live.sh" 2>&1); rc=$?
  if [ "$rc" != 0 ] && grep -qF "FAIL $expect" <<<"$out"; then echo "RED  $name (live run failed at: FAIL $expect)"; ok=$((ok+1))
  else echo "FAIL $name: live run rc=$rc and did not report 'FAIL $expect'; last lines: $(tail -n 3 <<<"$out" | tr '\n' ' ' | cut -c1-300)"; bad=$((bad+1)); fi
  # shellcheck source=/dev/null
  ( . "$(dirname "$0")/../../mysql/bootstrap/lib.sh" && dc "${PFX}m$i" --obs --profile backup down -v --remove-orphans >/dev/null 2>&1 ) || true
}
live_mut "TLS requirement off" "setting require_secure_transport" 'sub mysql/conf/10-hardening.cnf "require_secure_transport = ON" "require_secure_transport = OFF"'
live_mut "app_ro may INSERT" "app_ro: INSERT denied" 'sub mysql/bootstrap/10-roles.sql "GRANT SELECT ON \`app\`.* TO '"'"'app_ro'"'"'@'"'"'%'"'"';" "GRANT SELECT, INSERT ON \`app\`.* TO '"'"'app_ro'"'"'@'"'"'%'"'"';"'
live_mut "network root@% not dropped" "no anonymous account and no remote root" 'sub mysql/bootstrap/10-roles.sql "DROP USER IF EXISTS '"'"'root'"'"'@'"'"'%'"'"';" "SELECT 1;"'
live_mut "index dropped from a migration" "plan gate passes the workload" 'sub mysql/migrations/0004_idx_orders_customer_created.sql "ON orders (customer_id, created_at)" "ON orders (currency)"'
live_mut "exporter collector disabled" "metric mysql_binlog_size_bytes absent" 'sub mysql/compose.observability.yml "      - --collect.binlog_size
" ""'
echo "$ok ok, $bad failed"
[ "$bad" = 0 ] && [ "$ok" = 5 ]
