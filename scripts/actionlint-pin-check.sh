#!/usr/bin/env bash
# actionlint-pin-check.sh -- ONE source of truth for the actionlint version: `PIN=` in
# prod-new/template/scripts/actionlint-fitness.sh (it ships into every generated repo, so it cannot read a file of
# this repo). Every other actionlint pin FAILs unless it equals it: each `actionlint@vX` install and each
# `actionlint-X` cache-key token in .github/workflows/*.y*ml and prod-new/**/.github/workflows/*.y*ml.
# Two versions can disagree on what is clean. A lint of nothing is not a clean lint: no pin found anywhere FAILs.
#   actionlint-pin-check.sh [ROOT]     (default: the repo root)
set -euo pipefail
root="${1:-$(cd "$(dirname "$0")/.." && pwd)}"
src="$root/prod-new/template/scripts/actionlint-fitness.sh"
[[ -f "$src" ]] || { echo "actionlint-pin-check: FAIL: source of truth $src missing" >&2; exit 1; }
pin="$(sed -n 's/^PIN=\([0-9][0-9.]*\)[[:space:]]*$/\1/p' "$src" | head -n1)"
[[ -n "$pin" ]] || { echo "actionlint-pin-check: FAIL: no PIN=<version> line in $src" >&2; exit 1; }
n=0 bad=0
fdirs=(); for d in "$root/.github/workflows" "$root/prod-new"; do [[ -d "$d" ]] && fdirs+=("$d"); done
if (( ${#fdirs[@]} )); then
  wf_list=$(find "${fdirs[@]}" -path '*/.github/workflows/*' \( -name '*.yaml' -o -name '*.yml' \) -o -path "$root/.github/workflows/*" \( -name '*.yaml' -o -name '*.yml' \) 2>/dev/null) \
    || { echo "actionlint-pin-check: FAIL: find aborted (rc $?): a partial workflow list is not a result" >&2; exit 1; }
else wf_list=""; fi
wf_list=$(printf '%s\n' "$wf_list" | sort -u) || { echo "actionlint-pin-check: FAIL: sort aborted (rc $?): a partial list is not a result" >&2; exit 1; }
while IFS= read -r f; do
  [[ -n "$f" ]] || continue
  while IFS= read -r tok; do
    [[ -n "$tok" ]] || continue
    n=$((n+1))
    v="${tok##*[@-]}"; v="${v#v}"
    if [[ "$v" != "$pin" ]]; then
      echo "actionlint-pin-check: FAIL: ${f#"$root"/}: '$tok' is $v, the source of truth says $pin" >&2; bad=$((bad+1))
    fi
  done < <(grep -oE 'actionlint(@v|-)[0-9][0-9.]*[0-9]' "$f" | grep -v '^actionlint-fitness' || true)
done <<<"$wf_list"
[[ $n -gt 0 ]] || { echo "actionlint-pin-check: FAIL: no actionlint pin found in any workflow (a check of nothing)" >&2; exit 1; }
[[ $bad -eq 0 ]] || exit 1
echo "actionlint-pin-check: $n pins, all $pin"
