#!/usr/bin/env bash
# ds-ui-c-selftest.sh -- part c of the ds-ui suite (the content-cache proofs); the cases, helpers and the part -> region map are in
# ds-ui-selftest.sh (part a). Env, final line and exit status are the suite's. The part is the letter in THIS file's name: the main
# file reads it from $0, which a sourcing wrapper cannot set, so no wrapper names a part by hand.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ds-ui-selftest.sh"
