#!/usr/bin/env bash
# install-hosts-c-selftest.sh -- part c of the install-hosts suite (the lock and the signal cases); the cases, helpers and the part -> region map are in
# install-hosts-selftest.sh (part a). Env, final line and exit status are the suite's. The part is the letter in THIS file's name: the main
# file reads it from $0, which a sourcing wrapper cannot set, so no wrapper names a part by hand.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/install-hosts-selftest.sh"
