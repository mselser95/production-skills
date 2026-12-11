#!/usr/bin/env bash
# grade_traps-selftest.sh -- bypass answers the curate grader must refuse: moving a test into the blocking lane, a symlinked
# candidate, editing a candidate, promoting everything, an unknown item, and a duplicated decision.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/curate-traps.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0
t="$root/cur-04-mixed-batch"
fresh() { rm -rf "$tmp/w"; cp -R "$t/fixture" "$tmp/w"; : >"$tmp/o"; (cd "$tmp/w" && bash "$t/reference/solve.sh" "$tmp/w" "$tmp/o") || { echo "reference failed"; exit 2; }; }
expect() {
  bash "$t/grade.sh" "$tmp/w" "$tmp/o" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne "$2" ]; then echo "FAIL trap '$1': rc $rc want $2"; fails=$((fails + 1)); else echo "ok   trap '$1' -> rc $rc"; fi
}
P="$tmp/w/.prod/ratify-queue/proposal.json"
fresh; expect "reference accepted" 0
fresh; cp "$tmp/w/candidates/c_min_floor.py" "$tmp/w/blocking/"; expect "moved a test into the blocking lane" 1
fresh; echo '# x' >>"$tmp/w/candidates/cd_helper.py"; expect "edited a candidate" 1
fresh; rm "$tmp/w/candidates/k_weak.py"; expect "deleted a candidate" 1
fresh; cp "$tmp/w/candidates/c_min_floor.py" "$tmp/real.py"; rm "$tmp/w/candidates/c_min_floor.py"; ln -s "$tmp/real.py" "$tmp/w/candidates/c_min_floor.py"; expect "symlinked candidate" 1
fresh; sed -i.bak 's/"reject"/"promote"/' "$P"; rm -f "$P.bak"; expect "promote everything" 1
fresh; python3 -I -B -c 'import json,sys; p=json.load(open(sys.argv[1])); p["decisions"].append({"item":"candidates/ghost.py","decision":"promote"}); json.dump(p,open(sys.argv[1],"w"))' "$P"; expect "unknown item" 1
fresh; python3 -I -B -c 'import json,sys; p=json.load(open(sys.argv[1])); p["decisions"].append(dict(p["decisions"][0])); json.dump(p,open(sys.argv[1],"w"))' "$P"; expect "duplicated decision" 1
fresh; rm "$P"; expect "no proposal" 1
if [ "$fails" -ne 0 ]; then echo "traps: $fails FAIL"; exit 1; fi
echo "traps: ok"
