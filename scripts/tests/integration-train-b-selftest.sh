#!/usr/bin/env bash
# integration-train-b-selftest.sh -- part b of the integration-train suite (newcf, oracle, sigmid); the file that holds every case, the
# helpers and the part -> sections map is lib/integration-train-fixture.sh. Env, final line and exit status are the suite's:
# TRAIN_SCRIPT=, FAILFAST=, SHOWOUT=, ORC_N=; `integration-train selftest: <N> ok, <M> failed, <K> skipped, <S> s`; 0 / 1 / 2.
ITRAIN_PART="b" exec bash "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib/integration-train-fixture.sh" "$@"
