#!/usr/bin/env bash
# Hermetic selftest of this skill's graders beyond what lint proves (RED on empty, GREEN on reference):
# every task's reference/careless.txt -- the plausible careless answer its README names -- must be RED
# (exit 1, one JSON line), so a grader that only fails on an empty answer is caught. No agent, no network.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/.." && pwd)"
eval_root="$(cd "$root/../.." && pwd)"
# shellcheck source=/dev/null
source "$eval_root/lib/workdir.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/grade-selftest.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
n=0 bad=0
for t in "$root"/*/; do
  t="${t%/}"; name="$(basename "$t")"
  case "$name" in _*) continue ;; esac
  [[ -f "$t/reference/careless.txt" ]] || { echo "  FAIL  $name: no reference/careless.txt"; bad=$((bad + 1)); continue; }
  w="$tmp/w-$name"
  eval_mkworkdir "$t" "$w" || { echo "  FAIL  $name: no workdir"; bad=$((bad + 1)); continue; }
  out=$(cd "$tmp" && bash "$t/grade.sh" "$w" "$t/reference/careless.txt" 2>/dev/null); rc=$?
  n=$((n + 1))
  if [[ $rc -ne 1 ]] || ! printf '%s\n' "$out" | tail -n 1 | python3 -I -B -c 'import json,sys; assert isinstance(json.loads(sys.stdin.read()),dict)' 2>/dev/null; then
    echo "  FAIL  $name: careless answer graded rc=$rc, want 1 with a JSON line"; bad=$((bad + 1))
  fi
done
(( n > 0 )) || { echo "grade selftest: no task checked"; exit 2; }
(( bad )) && { echo "grade selftest: $bad failure(s) over $n task(s)"; exit 1; }
echo "grade selftest: ok -- $n careless answers all RED"
