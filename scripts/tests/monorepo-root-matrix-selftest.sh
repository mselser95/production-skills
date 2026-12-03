#!/usr/bin/env bash
# monorepo-root-matrix-selftest.sh -- the `matrix` part of the monorepo-root suite (see lib/monorepo-root-fixture.sh: the shared
# setup, the helpers and every case; this file only names the part this process owns). Env, final line and exit status
# are the suite's: MOD_SRC=<dir>, PYTHON=, MONOREPO_LIVE=, NO_PNPM=; `<N> ok, <M> failed[, K skipped]`; 0 / 1 / 2.
export MR_PART="matrix"
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/monorepo-root-fixture.sh"
