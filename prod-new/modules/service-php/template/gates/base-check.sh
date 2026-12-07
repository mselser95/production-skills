#!/usr/bin/env bash
# base-check.sh <base-sha>: run from the unit directory in a pull_request job. The check cannot pin itself (it carries the
# pins), so the BASE ref's copy of gates/unit-check.py is the authority: this fails when the pull request's copy differs
# from it anywhere outside the two pin tables, then runs the BASE copy over the pull request's tree with the pull
# request's tables (a moved pin is printed as an annotation for the reviewer; a pinned file edited without moving its pin
# fails). The workflow runs the BASE ref's copy of THIS script. Residual: a pull request that edits the workflow itself
# is judged by its own workflow; protect .github/ and gates/ with CODEOWNERS or a required workflow.
set -euo pipefail
base="${1:?usage: base-check.sh <base-sha>}"
p="$(git rev-parse --show-prefix)"
tmp="$(mktemp -d)"; trap 'rm -rf "${tmp:?}"' EXIT
if ! git show "$base:${p}gates/unit-check.py" >"$tmp/base.py" 2>/dev/null; then
  echo "::notice::the base ref has no gates/unit-check.py (first adoption of the unit): nothing to compare"; exit 0
fi
[ -f gates/unit-check.py ] || { echo "::error::gates/unit-check.py is missing in the pull request"; exit 1; }
strip() { sed -e '/^# PINS-BEGIN$/,/^# PINS-END$/d' -e '/^# LOCK-BEGIN$/,/^# LOCK-END$/d' "$1"; }
if ! diff -u <(strip "$tmp/base.py") <(strip gates/unit-check.py) >"$tmp/code.diff"; then
  cat "$tmp/code.diff"; echo "::error::gates/unit-check.py differs from the base ref outside the pin tables"; exit 1
fi
for t in PINS LOCK; do
  { diff <(sed -n "/^# $t-BEGIN\$/,/^# $t-END\$/p" "$tmp/base.py") <(sed -n "/^# $t-BEGIN\$/,/^# $t-END\$/p" gates/unit-check.py) || true; } | { grep '^[<>]' || true; } | sed 's/^/::notice::pin moved /'
done
PHPCHECK_PINS_FROM="$PWD/gates/unit-check.py" python3 -I -B "$tmp/base.py" "$PWD"
