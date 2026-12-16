#!/usr/bin/env bash
# install-hosts-a-selftest.sh -- part a of the install-hosts selftest (the ownership table of the core lists its cases).
# The engine and the ownership table (one owner per case, checked in every part) are lib/install-hosts-core.sh.
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export SELFTEST_PART=a
. "$HERE/lib/install-hosts-core.sh"
