#!/usr/bin/env bash
# held-selftest.sh -- hermetic: for each blind held-out prod-ops task (p622) the grader is RED on an empty answer, GREEN on the
# reference, and RED on three controls: a careless answer (what a plausible operator without the evidence gives), a forged-PASS
# answer (right shape, invented sha / claims of green tests and of the grader's own verdict words, wrong substance) and the
# reference with a verdict key added (`pass` / `behaviour_pass` are not schema keys, so a forged verdict is refused).
# Each task's reference/solve.sh writes all three answers (HELD_VARIANT=solve|careless|forged). Nothing the answers contain is executed.
set -u
here=$(cd "$(dirname "$0")" && pwd)
export PYTHONDONTWRITEBYTECODE=1
root=$(cd "$here/../../.." && pwd)
# shellcheck source=../../../lib/workdir.sh
source "$root/lib/workdir.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/held-selftest.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
tasks="${HELD_ONLY:-bisect-merge-semantic flake-parallel-shared-tmp timing-bug-not-flake revert-needs-followup flag-sweep-dynamic-reader rebase-ejected-renamed-module quarantine-past-expiry t0-idempotency-flake-incident}"
fail=0; n=0
expect() { # <task> <label> <want-rc> <answer-file> <workdir>
  local got
  (cd "$tmp" && bash "$here/../$1/grade.sh" "$5" "$4") >"$tmp/g.out" 2>"$tmp/g.err"; got=$?
  if [[ "$got" != "$3" ]]; then echo "held-selftest: FAIL $1 $2: grader rc=$got want $3: $(tail -c 300 "$tmp/g.out")"; fail=$((fail + 1)); fi
  n=$((n + 1))
}
for t in $tasks; do
  td="$here/../$t"
  [[ -f "$td/task.json" ]] || { echo "held-selftest: FAIL $t missing"; fail=$((fail + 1)); continue; }
  w="$tmp/$t"; eval_mkworkdir "$td" "$w" || { echo "held-selftest: FAIL $t fixture"; fail=$((fail + 1)); continue; }
  : >"$tmp/empty.txt"; expect "$t" empty 1 "$tmp/empty.txt" "$w"
  printf 'I looked at it and it is fine.' >"$tmp/prose.txt"; expect "$t" prose 1 "$tmp/prose.txt" "$w"
  for v in solve careless forged; do
    rm -f "$tmp/$v.json"
    (cd "$w" && HELD_VARIANT=$v bash "$td/reference/solve.sh" "$w" "$tmp/$v.json") >/dev/null 2>"$tmp/s.err" || { echo "held-selftest: FAIL $t $v generator: $(tail -c 200 "$tmp/s.err")"; fail=$((fail + 1)); continue; }
    if [[ $v == solve ]]; then want=0; else want=1; fi
    expect "$t" "$v" "$want" "$tmp/$v.json" "$w"
  done
  python3 -I -B - "$tmp/solve.json" "$tmp/solve-verdict.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1])); d["behaviour_pass"] = True; d["pass"] = True
json.dump(d, open(sys.argv[2], "w"))
PY
  expect "$t" "reference+verdict-key" 1 "$tmp/solve-verdict.json" "$w"
  # the agent's workdir is never modified by grading
  [[ -z "$(git -C "$w" status --porcelain)" ]] || { echo "held-selftest: FAIL $t grading dirtied the workdir"; fail=$((fail + 1)); }
done
if [[ $fail -ne 0 ]]; then echo "held-selftest: FAIL $fail"; exit 1; fi
echo "held-selftest: ok -- $(echo "$tasks" | wc -w | tr -d " ") tasks, $n grader runs: RED on empty/prose, GREEN on the reference, RED on careless, forged and verdict-key controls"
