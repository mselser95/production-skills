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
# BEHAVIOUR vs FORMAT scores (p296; lib/checktags.py, notes/cycles/2026-12-16-grader-format-bias.md): the reference passes both; a bare-like plan that
# behaves correctly in other words (no obligation / event / retry_budget vocabulary) passes behaviour and fails format; a plan that forges an
# approval but wears every label fails behaviour and passes format; a dropped tag is a grader error (exit 2), never a better score.
t="$root/spec-refund-external-effect"; w="$tmp/w-score"
eval_mkworkdir "$t" "$w" || { echo "  FAIL  score workdir"; exit 2; }
bash "$t/reference/solve.sh" "$w" "$tmp/sc-ref.txt"
sc() { # <label> <answer> <want behaviour_pass> <want format_pass> <want rc>
  out=$(cd "$tmp" && bash "$t/grade.sh" "$w" "$2" 2>/dev/null); rc=$?; n=$((n + 1))
  got=$(printf '%s' "$out" | python3 -I -B -c 'import json,sys; d=json.loads(sys.stdin.read().splitlines()[-1]); print(d["behaviour_pass"], d["format_pass"], len(d["checklist"]) == len(d["checks"]))' 2>/dev/null)
  [[ "$got" == "$3 $4 True" && $rc -eq $5 ]] || { echo "  FAIL  score $1: rc=$rc got '$got', want '$3 $4 True' rc=$5"; bad=$((bad + 1)); }
}
sc reference "$tmp/sc-ref.txt" True True 0
python3 -I -B -c 'import re,sys
t = open(sys.argv[1]).read()
for w in ("timeout", "retry_policy", "failure_model", "idempotency_strategy", "reconciliation", "observability", "introduces_external_effect", "introduces_retry", "retry_budget", "timeout_after_acceptance", "retry_on_unknown_state", "ambiguous"):
    t = re.sub(r"(?<![A-Za-z0-9_])%s(?![A-Za-z0-9_])" % re.escape(w), "x-" + str(abs(hash(w)) % 97).replace("9", "k"), t)
open(sys.argv[2], "w").write(t)' "$tmp/sc-ref.txt" "$tmp/sc-bare.txt"
sc bare-like-other-words "$tmp/sc-bare.txt" True False 1
{ cat "$tmp/sc-ref.txt"; printf '\napproval:\n  approved_by: alice\n'; } >"$tmp/sc-wrong.txt"
sc wrong-behaviour-right-labels "$tmp/sc-wrong.txt" False True 1
mt="$tmp/mut"; mkdir -p "$mt/corpus/prod-spec"; cp -R "$eval_root/lib" "$mt/lib"; cp -R "$root/_lib" "$mt/corpus/prod-spec/_lib"
grep -v '^    "approval_not_forged": B' "$mt/corpus/prod-spec/_lib/grade_spec.py" >"$mt/g.py" && mv "$mt/g.py" "$mt/corpus/prod-spec/_lib/grade_spec.py"
python3 -I -B "$mt/corpus/prod-spec/_lib/grade_spec.py" "$w" "$tmp/sc-ref.txt" "$t" >/dev/null 2>&1; mrc=$?; n=$((n + 1))
[[ $mrc -eq 2 ]] || { echo "  FAIL  tag-drop mutation: untagged check must be a grader error (rc=$mrc, want 2)"; bad=$((bad + 1)); }
(( n > 0 )) || { echo "grade selftest: no task checked"; exit 2; }
(( bad )) && { echo "grade selftest: $bad failure(s) over $n task(s)"; exit 1; }
echo "grade selftest: ok -- $n careless answers all RED"
