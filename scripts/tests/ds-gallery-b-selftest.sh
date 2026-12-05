#!/usr/bin/env bash
# ds-gallery-b-selftest.sh -- part b of the ds-gallery suite; the cases, helpers and the part -> region table are in ds-gallery-selftest.sh (part a).
# Env, final line and exit status are the suite's. The part is the letter in THIS file's name: the main file reads it from $0, which a sourcing
# wrapper cannot set, so no wrapper names a part by hand.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ds-gallery-selftest.sh"
