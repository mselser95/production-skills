#!/usr/bin/env bash
# assembled-unit-opensearch-selftest.sh -- check-fast of db-opensearch in an assembled repo (monorepo, single) with its repo.yaml and module-tree cases.
# Thin driver over lib/assembled-unit.sh (module table, cases, mutations are documented there). Hermetic: no Docker, no network.
# derived-from: scripts/assemble.py (module.json at a module root is always excluded) -- candidate, pinning: false, ttl: 2027-06-30
# Final line: "<N> ok, <M> failed[, K skipped]". Exit: 0 ok - 1 a case failed - 2 no case ran.
# shellcheck disable=SC2154  # tmp is set by au_init (sourced library)
set -uo pipefail
# shellcheck source=lib/assembled-unit.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/assembled-unit.sh"
au_init
au_lib_selftest >"$tmp/lib" 2>&1; au_tally "$tmp/lib"   # the lib's recogniser of "the selftest passes --manifest": real file accepted, evasions refused
au_run_parallel au_check_body "$(au_row db-opensearch)"
au_finish
