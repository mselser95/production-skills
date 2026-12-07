#!/usr/bin/env bash
# assembled-unit-broker-cache-selftest.sh -- the shipped `make check-fast` of broker-nats, cache-redis and broker-sqs in an assembled repo (layouts monorepo, single) with their module-tree cases, and `make verify` of cache-redis under the docker shim plus the selftest-count guard for nats and redis.
# Thin driver over lib/assembled-unit.sh (module table, cases, mutations are documented there). Hermetic: no Docker, no network.
# derived-from: scripts/assemble.py (module.json at a module root is always excluded) -- candidate, pinning: false, ttl: 2027-06-30
# Final line: "<N> ok, <M> failed[, K skipped]". Exit: 0 ok - 1 a case failed - 2 no case ran.
# shellcheck disable=SC2154  # tmp is set by au_init (sourced library)
set -uo pipefail
# shellcheck source=lib/assembled-unit.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/assembled-unit.sh"
au_init
au_shim
au_run_parallel au_check_body "$(au_row broker-nats)" "$(au_row cache-redis)" "$(au_row broker-sqs)"
au_run_parallel au_verify_body "$(au_vrow broker-nats)" "$(au_vrow cache-redis)"
# redis and mysql assembled TOGETHER: the redis SEC-KEY rule scans redis' OWN files, not the sibling's shipped selftest (which builds a key block on purpose);
# a key block in redis' own tree is still red.
au_sibling_body() {
  local d="$tmp/sib" o rc
  python3 -I -B "$here/scripts/assemble.py" --dest "$d" --layout monorepo --module cache-redis --module db-mysql >"$tmp/sib.asm" 2>&1 || { fail "redis+mysql: assembly" "$(tail -n 2 "$tmp/sib.asm" | tr '\n' ' ')"; return; }
  grep -q 'PRIVATE KEY' "$d/scripts/tests/mysql-selftest.sh" && pass "redis+mysql: the sibling's shipped selftest holds a key-block pattern (the case is not vacuous)" || fail "redis+mysql: precondition" "mysql-selftest.sh has no PRIVATE KEY text"
  o=$(cd "$d" && bash scripts/cache-check.sh 2>&1); rc=$?
  { [ "$rc" = 0 ] && ! grep -q '^FAIL SEC-KEY' <<<"$o"; } && pass "redis+mysql: cache-check is green next to a sibling that ships a key-block pattern" || fail "redis+mysql: cache-check" "rc=$rc $(grep -m1 '^FAIL' <<<"$o")"
  printf -- '-----BEGIN %s-----\n' 'PRIVATE KEY' > "$d/redis/conf/leaked.pem"
  o=$(cd "$d" && bash scripts/cache-check.sh 2>&1); rc=$?
  { [ "$rc" != 0 ] && grep -q '^FAIL SEC-KEY' <<<"$o"; } && pass "redis+mysql: a key block in redis' own tree is still red (SEC-KEY)" || fail "redis+mysql: own-tree key" "rc=$rc"
}
au_run_parallel au_sibling_body "sibling|x"
au_finish
