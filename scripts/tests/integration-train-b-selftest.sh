#!/usr/bin/env bash
# integration-train-b-selftest.sh -- part b of the integration-train suite. The cases, helpers and the part -> sections map live in
# lib/integration-train-fixture.sh, which this file SOURCES: the part is DERIVED FROM THIS FILE'S NAME (integration-train-<x>-selftest.sh),
# never from the environment, and the wrapper passes none. Env, final line and exit status are the suite's:
# TRAIN_SCRIPT=, FAILFAST=, SHOWOUT=, ORC_N=; `integration-train selftest: <N> ok, <M> failed, <K> skipped, <S> s`; 0 / 1 / 2.
# shellcheck source=lib/integration-train-fixture.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/integration-train-fixture.sh"
