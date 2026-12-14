#!/usr/bin/env bash
# shard-b-selftest.sh -- part b of the shard selftest: the scenarios lib/shard-selftest-core.sh's ownership table gives to part b.
# The engine and the table (one owner per scenario, checked in every part) are lib/shard-selftest-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SHARD_SELFTEST_PART=b
. "$HERE/lib/shard-selftest-core.sh"
