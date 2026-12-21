#!/usr/bin/env bash
# mirror-drift-check.sh -- the cheap form of install.sh's SOURCE DRIFT refusal.
# WHY (057a06b9, 2026-12-14): p171 edited _shared/probes/acceptance-audit-selftest.sh and not its vendored mirror under
# prod-new/template/scripts/tests/. install.sh refused with SOURCE DRIFT and three selftest shards went red; the pre-push guard had
# selected nothing that compares the two sides. The pair list is DERIVED from install.sh's `mirrors=(` array (the one list the
# pre-commit hook reads too), never copied.
#   mirror-drift-check.sh            compare every pair (cmp); exit 1 naming both paths and the fix on any drift
#   mirror-drift-check.sh --pairs    print the pairs, one `copy<TAB>original` per line (the guard uses it to select this check)
set -uo pipefail
root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd); cd "$root" || exit 2
# each stage's own status: grep exits 1 on "no line" (an empty result, reported below), 2+ on a real error; sed/tr/awk exit 0 or fail
blk=$(sed -n '/^mirrors=(/,/^)/p' install.sh) || { echo "mirror-drift-check: sed aborted reading install.sh" >&2; exit 2; }
blk=$(printf '%s' "$blk" | grep -v '^[[:space:]]*#'); g=$?
if (( g > 1 )); then echo "mirror-drift-check: grep aborted (rc $g)" >&2; exit 2; fi
blk=$(printf '%s' "$blk" | grep -oE '"[^"]+:[^"]+"'); g=$?
if (( g > 1 )); then echo "mirror-drift-check: grep aborted (rc $g)" >&2; exit 2; fi
pairs=$(printf '%s' "$blk" | tr -d '"' | awk -F: '{print $1 "\t" $2}') || { echo "mirror-drift-check: tr|awk aborted deriving the pairs" >&2; exit 2; }
if [[ -z "$pairs" ]]; then echo "mirror-drift-check: could not derive any mirror from install.sh (array renamed or reformatted?)" >&2; exit 2; fi
if [[ "${1:-}" == --pairs ]]; then printf '%s\n' "$pairs"; exit 0; fi
bad=0 n=0
while IFS=$'\t' read -r copy orig; do
  n=$((n + 1))
  if [[ ! -f "$copy" || ! -f "$orig" ]]; then
    echo "MIRROR MISSING: $copy <- $orig (one side is not on disk)" >&2; bad=1; continue
  fi
  if ! cmp -s "$copy" "$orig"; then
    echo "MIRROR DRIFT: $copy differs from $orig" >&2
    echo "  fix: cp '$orig' '$copy' && bash scripts/template-digest.sh --write && regenerate the assemble golden" >&2
    echo "       (bash scripts/tests/assemble-multi-unit-selftest.sh --print-golden > scripts/tests/fixtures/assemble-golden-d020897.txt, restore its header line)" >&2
    bad=1
  fi
done <<< "$pairs"
(( bad )) && exit 1
echo "mirror-drift-check: $n mirrored pair(s) identical"
