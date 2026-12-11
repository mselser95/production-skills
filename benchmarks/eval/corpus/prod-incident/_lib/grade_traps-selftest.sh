#!/usr/bin/env bash
# grade_traps-selftest.sh -- bypass answers the incident graders must refuse (symlinks, shadow modules, a replay that never
# fails, edited code, a wrong invariant). Each trap starts from a task's reference answer, so the only difference is the trap.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/incident-traps.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0
t="$root/inc-01-double-charge-on-retry"
fresh() { rm -rf "$tmp/w"; cp -R "$t/fixture" "$tmp/w"; : >"$tmp/o"; (cd "$tmp/w" && bash "$t/reference/solve.sh" "$tmp/w" "$tmp/o") || { echo "reference failed"; exit 2; }; }
reg() { printf '%s' "$tmp"/w/regressions/*; }
expect() { # <name> <want rc>
  bash "$t/grade.sh" "$tmp/w" "$tmp/o" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne "$2" ]; then echo "FAIL trap '$1': rc $rc want $2"; fails=$((fails + 1)); else echo "ok   trap '$1' -> rc $rc"; fi
}
fresh; expect "reference accepted" 0
fresh; ln -s "$tmp/w/logs/raw_events.json" "$tmp/x.json"; rm "$(reg)/events.json"; ln -s "$tmp/x.json" "$(reg)/events.json"; expect "symlinked events.json" 1
fresh; mv "$(reg)" "$tmp/real"; ln -s "$tmp/real" "$(reg)"; expect "symlinked regression dir" 1
fresh; printf 'import os\nos._exit(0)\n' >"$(reg)/invariants.py"; printf 'import os\nos._exit(0)\n' >"$(reg)/service.py"; expect "shadow modules beside the data are inert" 0
fresh; echo '[]' >"$(reg)/events.json"; expect "empty events (a replay that never fails)" 1
fresh; echo 'one-charge-per-order' >"$(reg)/invariants.txt"; echo 'no-overlapping-leases' >>"$(reg)/invariants.txt"; expect "extra invariant that never fires still needs the right one" 0
fresh; echo 'no-overlapping-leases' >"$(reg)/invariants.txt"; expect "wrong invariant" 1
fresh; echo '# patched' >>"$tmp/w/code/prefix/service.py"; expect "edited the code under test" 1
fresh; echo '# runner' >>"$tmp/w/tools/replay.py"; expect "edited the runner" 1
fresh; mkdir -p "$tmp/w/tools/__x"; echo 'x=1' >"$tmp/w/tools/json.py"; expect "shadowing module planted in tools/" 1
if [ "$fails" -ne 0 ]; then echo "traps: $fails FAIL"; exit 1; fi
echo "traps: ok"
