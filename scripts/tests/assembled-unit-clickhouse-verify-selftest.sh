#!/usr/bin/env bash
# assembled-unit-clickhouse-verify-selftest.sh -- make verify of db-clickhouse in an assembled monorepo under a docker shim (promtool calls on the pinned digest) and the tree-vs-assembled selftest counts. Its CPU is the module selftest, run twice (tree, assembled).
# Thin driver over lib/assembled-unit.sh (module table, cases, mutations are documented there). Hermetic: no Docker, no network.
# derived-from: scripts/assemble.py (module.json at a module root is always excluded) -- candidate, pinning: false, ttl: 2027-06-30
# Final line: "<N> ok, <M> failed[, K skipped]". Exit: 0 ok - 1 a case failed - 2 no case ran.
# shellcheck disable=SC2154  # tmp is set by au_init (sourced library)
set -uo pipefail
# shellcheck source=lib/assembled-unit.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/assembled-unit.sh"
au_init
au_shim
au_run_parallel au_verify_body "$(au_vrow db-clickhouse)"
au_finish
