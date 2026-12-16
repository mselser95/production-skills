#!/usr/bin/env bash
# monorepo-root-ci-b-selftest.sh -- part b of the monorepo-root CI selftest: the pooled cases monorepo-root-ci-selftest.sh (part a) leaves to it
# (the even-numbered calls; see PARTS there). Same engine, same file; SELFTEST_PART=all there runs both.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=b
exec bash "$HERE/monorepo-root-ci-selftest.sh" "$@"
