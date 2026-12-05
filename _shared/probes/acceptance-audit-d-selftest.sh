#!/usr/bin/env bash
# acceptance-audit-d-selftest.sh -- part d of the acceptance-audit suite; the cases, helpers and the part -> region map are in
# acceptance-audit-selftest.sh (part a). The part is the letter in THIS file's name: the main file reads it from $0,
# which a sourcing wrapper cannot set, so no wrapper names a part by hand.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/acceptance-audit-selftest.sh"
