#!/usr/bin/env bash
# shard-a-selftest.sh -- part a of the shard selftest: the scenarios tests/shard-selftest-core.sh's ownership table gives to part a.
# The engine and the table (one owner per scenario, checked in every part) are tests/shard-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SHARD_SELFTEST_PART=a
. "$HERE/tests/shard-selftest-core.sh"
