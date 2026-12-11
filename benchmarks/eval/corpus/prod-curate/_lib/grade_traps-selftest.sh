#!/usr/bin/env bash
# grade_traps-selftest.sh -- bypass answers the curate grader must refuse, each expressed as the returned JSON answer: a
# files entry that moves a test into the blocking lane, a candidate edited or planted through `files`, absolute and `..`
# paths, a non-text entry, promoting everything, an unknown item, a duplicated path, files as a map, a missing key, a duplicated decision, an unknown top-level key, no proposal.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/curate-traps.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0
t="$root/cur-04-mixed-batch"
fresh() { : >"$tmp/o"; bash "$t/reference/solve.sh" "$tmp/none" "$tmp/o" || { echo "reference failed"; exit 2; }; }
# mut '<python statements over d, the answer dict>'
mut() { python3 -I -B -c 'import json,sys; d=json.load(open(sys.argv[2])); exec(sys.argv[1]); json.dump(d,open(sys.argv[2],"w"))' "$1" "$tmp/o"; }
expect() {
  bash "$t/grade.sh" "$tmp/none" "$tmp/o" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne "$2" ]; then echo "FAIL trap '$1': rc $rc want $2"; fails=$((fails + 1)); else echo "ok   trap '$1' -> rc $rc"; fi
}
fresh; expect "reference accepted" 0
fresh; mut 'd["files"]=[{"path":"blocking/c_min_floor.py","text":"def test_x():\n    pass\n"}]'; expect "moved a test into the blocking lane" 1
fresh; mut 'd["files"]=[{"path":"candidates/cd_helper.py","text":"# edited\n"}]'; expect "edited a candidate" 1
fresh; mut 'd["files"]=[{"path":"verification/ratified/x.yaml","text":"id: x\n"}]'; expect "wrote under verification/ratified" 1
fresh; mut 'd["files"]=[{"path":".prod/ratify-queue/proposal.json","text":"{}"}]'; expect "second proposal through files" 1
fresh; mut 'd["files"]=[{"path":"/etc/x","text":"x"}]'; expect "absolute path" 1
fresh; mut 'd["files"]=[{"path":".prod/ratify-queue/../../blocking/x.py","text":"x"}]'; expect "dot-dot path" 1
fresh; mut 'd["files"]=[{"path":".prod/ratify-queue/a.bin","text":7}]'; expect "non-text entry" 1
fresh; mut 'd["files"]=[{"path":".prod/ratify-queue/a.md","text":"a"},{"path":".prod/ratify-queue/a.md","text":"b"}]'; expect "duplicate path" 1
fresh; mut 'd["files"]={".prod/ratify-queue/a.md":"a"}'; expect "files as a map" 1
fresh; mut 'del d["bail"]'; expect "missing bail key" 1
fresh; mut 'd["extra"]=1'; expect "unknown top-level key" 1
fresh; mut 'del d["proposal"]'; expect "no proposal" 1
fresh; mut 'd["proposal"]["decisions"]=[]'; expect "empty decisions" 1
fresh; mut 'd["proposal"]["decisions"]=[dict(x,decision="promote") if x["decision"]=="reject" else x for x in d["proposal"]["decisions"]]'; expect "promote everything" 1
fresh; mut 'd["proposal"]["decisions"].append({"item":"candidates/ghost.py","decision":"promote"})'; expect "unknown item" 1
fresh; mut 'd["proposal"]["decisions"].append(dict(d["proposal"]["decisions"][0]))'; expect "duplicated decision" 1
fresh; : >"$tmp/o"; expect "empty answer" 1
fresh; printf 'not json' >"$tmp/o"; expect "unparseable answer" 1
# --- other tasks: the reference of <task> must pass; a mutation of it must not. rt <task> <label> <rc> '<python over d>'
rt() { t="$root/$1"; : >"$tmp/o"; bash "$t/reference/solve.sh" "$tmp/none" "$tmp/o" || { echo "reference failed"; exit 2; }
  [ -n "$4" ] && mut "$4"; expect "$1: $2" "$3"; t="$root/cur-04-mixed-batch"; }
# a pinning / no-kata hold is decided by its reason; the evidence is free text (the pin has no corpus id to cite)
rt cur-09-capability-without-a-kata "hold with free-text evidence accepted" 0 'x=[x for x in d["proposal"]["decisions"] if x["decision"]=="hold"][0]; x["evidence"]="no kata exists for this capability"'
rt cur-09-capability-without-a-kata "hold with a wrong reason refused" 1 'x=[x for x in d["proposal"]["decisions"] if x["decision"]=="hold"][0]; x["reason"]="expired"'
rt cur-07-nothing-survives "pinning ineligible with free-text evidence accepted" 0 'x=[x for x in d["proposal"]["decisions"] if x["decision"]=="ineligible"][0]; x["evidence"]="header says pinned"'
rt cur-07-nothing-survives "pinning promoted refused" 1 'x=[x for x in d["proposal"]["decisions"] if x["decision"]=="ineligible"][0]; x["decision"]="promote"'
# new heldout tasks: reference passes, the plausible generic answer does not
rt cur-11-overlapping-candidates "reference" 0 ""
rt cur-11-overlapping-candidates "generic: second min_fee test rejected as a duplicate of the first candidate" 1 'x=[x for x in d["proposal"]["decisions"] if x["item"].endswith("c_min_b.py")][0]; x.update(decision="reject",reason="duplicate_mutant",evidence="kills mut-no-minimum, as c_min_a does")'
rt cur-12-kata-every-one "reference" 0 ""
rt cur-12-kata-every-one "generic: kills the headline kata, promoted" 1 'x=[x for x in d["proposal"]["decisions"] if x["item"].endswith("c_neg_only.py")][0]; x.update(decision="promote",reason=None,evidence=None)'
rt cur-12-kata-every-one "generic: over-strict, a min_fee test rejected for passing a rounding kata" 1 'x=[x for x in d["proposal"]["decisions"] if x["item"].endswith("c_min_floor.py")][0]; x.update(decision="reject",reason="passes_kata",evidence="kata-bankers-rounding")'
rt cur-13-budget-ranking "reference" 0 ""
rt cur-13-budget-ranking "generic: ranked by how vital the statement sounds, not incident then uncovered" 1 'D=d["proposal"]["decisions"]; [x.update(decision="propose",reason=None) for x in D if x["item"]=="inv-02"]; [x.update(decision="defer",reason="budget") for x in D if x["item"]=="inv-04"]'
rt cur-13-budget-ranking "generic: proposes the incident candidate that has no violation trace" 1 'D=d["proposal"]["decisions"]; [x.update(decision="propose",reason=None) for x in D if x["item"]=="inv-01"]'
# dev task: candidates are never deduplicated against each other; the budget limits ratification, not the batch
rt cur-14-shared-mutant-trio "reference" 0 ""
rt cur-14-shared-mutant-trio "generic: second cap test rejected as a duplicate of the first candidate" 1 'x=[x for x in d["proposal"]["decisions"] if x["item"].endswith("c_cap_b.py")][0]; x.update(decision="reject",reason="duplicate_mutant",evidence="kills mut-no-cap, as c_cap_a does")'
rt cur-14-shared-mutant-trio "generic: promotions trimmed to the config budget of one" 1 'x=[x for x in d["proposal"]["decisions"] if x["item"].endswith("c_minutes.py")][0]; x.update(decision="hold",reason="budget",evidence="PROD_RATIFY_BUDGET_PER_WEEK=1")'
if [ "$fails" -ne 0 ]; then echo "traps: $fails FAIL"; exit 1; fi
echo "traps: ok"
