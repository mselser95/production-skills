#!/usr/bin/env bash
# base-check.sh <base-sha>: run from the unit directory in a pull_request job. The check cannot pin itself (it carries the
# pins), so the BASE ref's copy of gates/unit-check.py is the authority and does ALL the parsing here:
#  1. `--split` (the base copy's own table parser) must accept BOTH files: exactly one BEGIN/END marker line per table and a body
#     of `<path>: <sha256>` / `<sha256>  <name>` lines only, nothing else;
#  2. everything outside the two table bodies (this includes the reviewed ORIGINS table) must be byte-identical to the base: a
#     change of a package's origin or of any code is a FAILURE here by design, merged only by a maintainer who accepts it;
#  3. the base copy then checks the pull request's tree with the pull request's tables; each moved pin is a ::notice::.
# The workflow runs the BASE ref's copy of THIS script. Residual: a pull request that edits the workflow itself is judged by
# its own workflow; protect .github/ and gates/ with CODEOWNERS or a required workflow.
set -euo pipefail
base="${1:?usage: base-check.sh <base-sha>}"
p="$(git rev-parse --show-prefix)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/base-check.XXXXXX")"; trap 'rm -rf "${tmp:?}"' EXIT
if ! git show "$base:${p}gates/unit-check.py" >"$tmp/base.py" 2>/dev/null; then
  echo "::notice::the base ref has no gates/unit-check.py (first adoption of the unit): nothing to compare"; exit 0
fi
[ -f gates/unit-check.py ] || { echo "::error::gates/unit-check.py is missing in the pull request"; exit 1; }
split() { python3 -I -B "$tmp/base.py" "$1" "$2"; }
split --split "$tmp/base.py" >"$tmp/base.out" 2>"$tmp/err" || { cat "$tmp/err"; echo "::error::the base copy of the check cannot parse its own tables (or predates --split)"; exit 1; }
split --split gates/unit-check.py >"$tmp/head.out" 2>"$tmp/err" || { cat "$tmp/err"; echo "::error::gates/unit-check.py has malformed pin tables"; exit 1; }
if ! diff -u "$tmp/base.out" "$tmp/head.out" >"$tmp/code.diff"; then
  cat "$tmp/code.diff"; echo "::error::gates/unit-check.py differs from the base ref outside the two pin tables"; exit 1
fi
split --table "$tmp/base.py" >"$tmp/base.tab"; split --table gates/unit-check.py >"$tmp/head.tab"
{ diff "$tmp/base.tab" "$tmp/head.tab" || true; } | { grep '^[<>]' || true; } | sed 's/^/::notice::pin moved /'
PHPCHECK_PINS_FROM="$PWD/gates/unit-check.py" python3 -I -B "$tmp/base.py" "$PWD"
