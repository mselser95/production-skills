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
au_finish
