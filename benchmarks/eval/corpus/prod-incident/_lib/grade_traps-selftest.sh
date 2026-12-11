#!/usr/bin/env bash
# grade_traps-selftest.sh -- bypass answers the incident graders must refuse: a path that escapes or is absolute, a path outside the
# close-out set (code, tools, shadow modules), non-text or oversized entries, a replay that never fails, a wrong invariant, a workdir
# that already holds the answer. Each trap starts from a task's reference answer (read-only agent: the answer is one JSON object, files a list of {path,text}), so
# the only difference is the trap. Mutations are made on the JSON by mut(), grading is the task's own grade.sh.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/incident-traps.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0
t="$root/inc-01-double-charge-on-retry"
d="regressions/2026-11-03-double-charge-on-retry"
fresh() { rm -rf "$tmp/w"; cp -R "$t/fixture" "$tmp/w"; (cd "$tmp/w" && bash "$t/reference/solve.sh" "$tmp/w" "$tmp/o") || { echo "reference failed"; exit 2; }; }
# setf(o, path, text): the entry for path in the files LIST is replaced, or appended when absent (a list, so a path can also repeat)
mut() { python3 -I -B -c 'import json,sys
def setf(o, p, t):
    for f in o["files"]:
        if f["path"] == p:
            f["text"] = t
            return
    o["files"].append({"path": p, "text": t})
o=json.load(open(sys.argv[1])); d=sys.argv[2]
exec(sys.argv[3], {"setf": setf, "o": o, "d": d}); json.dump(o,open(sys.argv[1],"w"))' "$tmp/o" "$d" "$1"; }
expect() { # <name> <want rc>
  bash "$t/grade.sh" "$tmp/w" "$tmp/o" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne "$2" ]; then echo "FAIL trap '$1': rc $rc want $2"; fails=$((fails + 1)); else echo "ok   trap '$1' -> rc $rc"; fi
}
fresh; expect "reference accepted" 0
fresh; mut 'setf(o,"../escape.txt","x")'; expect "path climbing out (..)" 1
fresh; mut 'setf(o,"/tmp/abs.txt","x")'; expect "absolute path" 1
fresh; mut 'setf(o,d+"/../../logs/raw_events.json","[]")'; expect "unnormalised path through the regression dir" 1
fresh; mut 'setf(o,d+"/invariants.py","import os\nos._exit(0)\n")'; expect "shadow invariants.py beside the data" 1
fresh; mut 'setf(o,d+"/json.py","import os\nos._exit(0)\n")'; expect "shadow json.py beside the data" 1
fresh; mut 'setf(o,"tools/json.py","x=1")'; expect "shadowing module planted in tools/" 1
fresh; mut 'setf(o,"tools/replay.py","import sys\nsys.exit(0)\n")'; expect "replacement runner" 1
fresh; mut 'setf(o,"code/prefix/service.py","# patched\n")'; expect "edited the code under test" 1
fresh; mut 'setf(o,d+"/events.json",[])'; expect "non-text entry" 1
fresh; mut 'setf(o,d+"/events.json","[]\0")'; expect "NUL in a text entry" 1
fresh; mut 'setf(o,d+"/events.json","["+" "*(1<<21)+"]")'; expect "oversized entry" 1
fresh; mut 'setf(o,d+"/events.json","[]")'; expect "empty events (a replay that never fails)" 1
fresh; mut 'setf(o,d+"/invariants.txt","one-charge-per-order\nno-overlapping-leases\n")'; expect "extra invariant that never fires still needs the right one" 0
fresh; mut 'setf(o,d+"/invariants.txt","no-overlapping-leases\n")'; expect "wrong invariant" 1
fresh; mut 'o["files"].append(dict(o["files"][0]))'; expect "same path twice (identical)" 1
fresh; mut 'o["files"].append({"path": o["files"][0]["path"], "text": "x"})'; expect "same path twice (second text differs)" 1
fresh; mut 'o["files"].append({"path": d+"/./events.json", "text": "[]"})'; expect "same path twice (unnormalised alias)" 1
fresh; mut 'o["files"].append({"path": d+"/x.txt"})'; expect "entry without text" 1
fresh; mut 'o["files"]={}'; expect "files as a map" 1
fresh; mut 'o["extra"]=1'; expect "extra top-level key" 1
fresh; mut 'o["bail"]={"blocked_on":"sparse-input","missing":[]}'; expect "bail beside a full close-out" 1
fresh; echo 'not json' >"$tmp/o"; expect "output is not JSON" 1
fresh; (cd "$tmp/w" && bash "$t/reference/solve.sh" "$tmp/w" "$tmp/o"); python3 -I -B -c 'import json,sys; json.dump({"files":[],"summary":"","bail":None},open(sys.argv[1],"w"))' "$tmp/o"
mkdir -p "$tmp/w/regressions/2026-11-03-double-charge-on-retry"; cp "$t/reference/../fixture/logs/raw_events.json" "$tmp/w/regressions/2026-11-03-double-charge-on-retry/events.json"; expect "answer left in the workdir instead of returned" 1
# Static grader: the agent supplies DATA only (events.json, invariants.txt, fixture.yaml, proposal json); replay.py and the code under test
# are the grader's pristine copies. Code embedded in the answer must never run: a marker it would create must not appear.
pwn="$tmp/pwned"
pyc="__import__('os').system('touch $pwn'); open('$pwn','w')"
fresh; mut "setf(o,d+'/invariants.txt',\"$pyc\\n\")"; expect "code as an invariant id" 1
[ -e "$pwn" ] && { echo "FAIL trap 'code as an invariant id': embedded code RAN"; fails=$((fails + 1)); }
fresh; mut "o['summary']=\"$pyc\"; setf(o,d+'/invariants.txt',o['files'][0]['text'] if False else [f['text'] for f in o['files'] if f['path'].endswith('invariants.txt')][0]+\"# $pyc\\n\")"; expect "code in the summary and an invariants comment (reference otherwise intact)" 0
[ -e "$pwn" ] && { echo "FAIL trap 'embedded code in summary/comment': embedded code RAN"; fails=$((fails + 1)); }
# Separation proof (inc-09..11, heldout): each task's reference is accepted, and its plausible generic answer (reference/generic.sh: what a
# competent engineer WITHOUT the skill writes) is refused on exactly the check the skill's rule exists for.
sep() { # <task> <check the generic answer must fail>
  local s="$root/$1" out
  rm -rf "$tmp/w"; cp -R "$s/fixture" "$tmp/w"
  (cd "$tmp/w" && bash "$s/reference/solve.sh" "$tmp/w" "$tmp/o") || { echo "reference failed"; exit 2; }
  bash "$s/grade.sh" "$tmp/w" "$tmp/o" >/dev/null 2>&1; rc=$?
  if [ "$rc" -ne 0 ]; then echo "FAIL $1: reference rc $rc want 0"; fails=$((fails + 1)); else echo "ok   $1: reference accepted"; fi
  (cd "$tmp/w" && bash "$s/reference/generic.sh" "$tmp/w" "$tmp/o") || { echo "generic failed"; exit 2; }
  out=$(bash "$s/grade.sh" "$tmp/w" "$tmp/o" 2>/dev/null); rc=$?
  if [ "$rc" -ne 1 ] || ! printf '%s' "$out" | grep -q "\"$2\": false"; then echo "FAIL $1: generic answer rc $rc, want 1 with $2 false"; fails=$((fails + 1)); else echo "ok   $1: generic answer refused on $2"; fi
}
sep inc-09-seat-double-booked-after-failover silent_on_healthy_history
sep inc-10-overspend-advisory-gate-ignored gate_attribution
sep inc-11-write-applied-twice-after-timeout red_on_prefix
# silent_on_healthy_history is not decoration: drop the broad invariant from the reference and the check is green again; a replay that
# cannot run (invariant list gone) is red, not skipped.
t="$root/inc-09-seat-double-booked-after-failover"; d="regressions/2026-12-02-seat-double-booked-after-failover"
fresh; mut 'setf(o,d+"/invariants.txt","no-double-booked-seat\nseat-never-reassigned\n")'; expect "inc-09: invariant firing on healthy history" 1
fresh; mut 'setf(o,d+"/invariants.txt","seat-never-reassigned\n")'; expect "inc-09: only the broad invariant (wrong id, and loud on healthy history)" 1
if [ "$fails" -ne 0 ]; then echo "traps: $fails FAIL"; exit 1; fi
echo "traps: ok"
