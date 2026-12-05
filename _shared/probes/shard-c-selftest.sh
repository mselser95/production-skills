#!/usr/bin/env bash
# shard-c-selftest.sh -- part c of the shard suite; the cases, helpers and the part -> scenario map are in
# shard-selftest.sh (part a). The part is the letter in THIS file's name: the main file reads it from $0,
# which a sourcing wrapper cannot set, so no wrapper names a part by hand.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/shard-selftest.sh"
