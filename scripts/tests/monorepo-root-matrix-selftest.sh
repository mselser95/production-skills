#!/usr/bin/env bash
# monorepo-root-matrix-selftest.sh -- part `a` of the `matrix` family of the monorepo-root suite (see lib/monorepo-root-fixture.sh: the shared
# setup, the helpers, every case and the table that says which chunks this file runs). The part is DERIVED FROM THIS FILE'S NAME by the
# lib; nothing here names it, and the environment cannot. Env, final line and exit status are the suite's: MOD_SRC=<dir>, PYTHON=,
# MONOREPO_LIVE=, NO_PNPM=; `<N> ok, <M> failed[, K skipped]`; 0 / 1 / 2. `--identity` prints the part and its chunks and runs nothing.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/monorepo-root-fixture.sh"
