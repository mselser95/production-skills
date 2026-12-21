#!/usr/bin/env bash
# assembled-unit-broker-cache-selftest.sh -- the shipped `make check-fast` of broker-nats, broker-rabbitmq, cache-redis and broker-sqs in an assembled repo (layouts monorepo, single) with their module-tree cases, and `make verify` of cache-redis under the docker shim plus the selftest-count guard for nats and redis.
# Thin driver over lib/assembled-unit.sh (module table, cases, mutations are documented there). Hermetic: no Docker, no network.
# derived-from: scripts/assemble.py (module.json at a module root is always excluded) -- candidate, pinning: false, ttl: 2027-06-30
# Final line: "<N> ok, <M> failed[, K skipped]". Exit: 0 ok - 1 a case failed - 2 no case ran.
# shellcheck disable=SC2154  # tmp is set by au_init (sourced library)
set -uo pipefail
# shellcheck source=lib/assembled-unit.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/assembled-unit.sh"
au_init
au_shim
au_run_parallel au_check_body "$(au_row broker-nats)" "$(au_row broker-rabbitmq)" "$(au_row cache-redis)" "$(au_row broker-sqs)"
au_run_parallel au_verify_body "$(au_vrow broker-nats)" "$(au_vrow broker-rabbitmq)" "$(au_vrow cache-redis)"
# redis and mysql assembled TOGETHER: the redis SEC-KEY rule scans the WHOLE repository root (it is the only key scan a generated repo has), so no shipped module
# file may carry a literal key header (selftests build theirs at run time); a key block anywhere in the assembled repo is red.
au_sibling_body() {
  local d="$tmp/sib" o rc w
  python3 -I -B "$here/scripts/assemble.py" --dest "$d" --layout monorepo --module cache-redis --module db-mysql >"$tmp/sib.asm" 2>&1 || { fail "redis+mysql: assembly" "$(tail -n 2 "$tmp/sib.asm" | tr '\n' ' ')"; return; }
  w=$(grep -rIl -e 'BEGIN [A-Z ]*PRIVATE KEY' "$mods_dir" 2>/dev/null | head -n 3 | tr '\n' ' ')
  [ -z "$w" ] && pass "no shipped module file carries a literal key header (prod-new/modules, repo-wide)" || fail "a shipped module file carries a literal key header" "$w"
  o=$(cd "$d" && bash scripts/cache-check.sh 2>&1); rc=$?
  { [ "$rc" = 0 ] && ! grep -q '^FAIL SEC-KEY' <<<"$o"; } && pass "redis+mysql: cache-check is green on the assembled pair" || fail "redis+mysql: cache-check" "rc=$rc $(grep -m1 '^FAIL' <<<"$o")"
  local where
  for where in redis/conf/leaked.pem .env notes.txt mysql/conf/leaked.pem scripts/other.sh; do
    mkdir -p "$d/$(dirname "$where")"; printf -- '-----BEGIN %s-----\n' 'PRIVATE KEY' > "$d/$where"
    o=$(cd "$d" && bash scripts/cache-check.sh 2>&1); rc=$?
    { [ "$rc" != 0 ] && grep -q '^FAIL SEC-KEY' <<<"$o"; } && pass "redis+mysql: a key block in $where is red (SEC-KEY scans the whole root)" || fail "redis+mysql: key block in $where" "rc=$rc"
    rm -f "$d/$where"
  done
  # mutant: the scan narrowed back to the unit's own tree must be caught by the cases above (a key in the root .env goes unseen under it)
  python3 -I - "$d/scripts/cache-check.sh" <<'PYM'
import sys
p = sys.argv[1]; t = open(p).read(); o = '"$ROOT" >/dev/null 2>&1 && fail SEC-KEY'
if o not in t: sys.exit(1)
open(p, "w").write(t.replace(o, '"$U" >/dev/null 2>&1 && fail SEC-KEY', 1))
PYM
  printf -- '-----BEGIN %s-----\n' 'PRIVATE KEY' > "$d/.env"
  o=$(cd "$d" && bash scripts/cache-check.sh 2>&1); rc=$?
  { [ "$rc" = 0 ] && ! grep -q '^FAIL SEC-KEY' <<<"$o"; } && pass "redis+mysql: mutant (scan narrowed to redis/) is RED on the cases above: a root .env key stays unseen" || fail "redis+mysql: narrowing mutant" "rc=$rc, the narrowed scan still saw the key"
  { [ "$rc" = 0 ] && ! grep -q "^FAIL SEC-KEY" <<<"$o"; } && echo "MUTATION-RED: scan-narrowed-to-unit"
}
au_run_parallel au_sibling_body "sibling|x"
au_finish
