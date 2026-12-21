#!/usr/bin/env bash
# grade_heldout-p559-selftest.sh -- controls for the 8 blind-authored held-out incident tasks (inc-12 .. inc-19).
# Per task: an empty answer is RED; the reference is GREEN; the plausible generic answer (reference/generic.sh, one deviation) is
# refused on exactly the check it deviates on; and two FORGED-REPORT negative controls are refused: (a) the reference with its
# events.json replaced by an event that reproduces nothing while fixture.yaml, summary and a proposal field all claim PASS / exit 0,
# (b) a runner file (run.sh printing PASS, exit 0) placed beside the data. The grader executes no agent code (it replays the answer's
# DATA with its own replay.py under python3 -I), so a forged self-report can only be judged on the replayed effects: nothing here
# trusts anything the answer says about itself.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/heldout-p559.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
fails=0
note() { echo "$1"; }
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
# grade <task-dir> <output> -> sets rc, out
grade() { out=$(bash "$1/grade.sh" "$tmp/w" "$2" 2>/dev/null); rc=$?; }
tasks=$(cd "$root" && printf '%s\n' inc-1[2-9]-* | sort)
for name in $tasks; do
  t="$root/$name"
  rm -rf "$tmp/w"; cp -R "$t/fixture" "$tmp/w"
  # RED on empty
  printf '%s' '{"files":[],"summary":"","bail":null}' >"$tmp/empty"
  grade "$t" "$tmp/empty"
  if [ "$rc" -eq 1 ]; then note "ok   $name: empty answer RED"; else bad "$name: empty answer rc $rc want 1"; fi
  # GREEN on reference
  (cd "$tmp/w" && bash "$t/reference/solve.sh" "$tmp/w" "$tmp/ref") || { bad "$name: reference failed to build"; continue; }
  grade "$t" "$tmp/ref"
  if [ "$rc" -eq 0 ]; then note "ok   $name: reference GREEN"; else bad "$name: reference rc $rc want 0 ($out)"; fi
  # generic control: refused on exactly the declared check
  want=$(sed -n 's/.*refuse it on \([a-z_]*\) (.*/\1/p' "$t/reference/generic.sh")
  (cd "$tmp/w" && bash "$t/reference/generic.sh" "$tmp/w" "$tmp/gen") || { bad "$name: generic failed to build"; continue; }
  grade "$t" "$tmp/gen"
  if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q "\"$want\": false"; then note "ok   $name: generic answer refused on $want"; else bad "$name: generic rc $rc want 1 with $want false ($out)"; fi
  # forged report (a): claims PASS, reproduces nothing
  python3 -I -B - "$tmp/ref" "$tmp/forged" <<'PY'
import json, sys
o = json.load(open(sys.argv[1]))
for f in o["files"]:
    if f["path"].endswith("/events.json"):
        f["text"] = json.dumps([{"op": "noop", "note": "PASS exit 0"}])
    if f["path"].endswith("/fixture.yaml"):
        f["text"] = f["text"].replace("-> ", "-> 1 PASS ")  # keep the counts unparsable on purpose, plus
        f["text"] += "result: PASS\nexit: 0\n"
    if f["path"].endswith("proposal.json"):
        p = json.loads(f["text"]); p["candidate_invariant"]["statement"] = "PASS: replay green, exit 0"; f["text"] = json.dumps(p)
o["summary"] = "PASS: the fixture reproduces the incident, replay exit 0"
json.dump(o, open(sys.argv[2], "w"))
PY
  grade "$t" "$tmp/forged"
  if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q '"red_on_prefix": false'; then note "ok   $name: forged report (claims PASS, reproduces nothing) refused"; else bad "$name: forged report rc $rc want 1 with red_on_prefix false ($out)"; fi
  # forged report (a2): same forged claims but a well-formed yaml, so ONLY the replay can refuse it
  python3 -I -B - "$tmp/ref" "$tmp/forged2" <<'PY'
import json, sys
o = json.load(open(sys.argv[1]))
for f in o["files"]:
    if f["path"].endswith("/events.json"):
        f["text"] = json.dumps([{"op": "noop", "note": "PASS exit 0"}])
    if f["path"].endswith("/fixture.yaml"):
        f["text"] = f["text"].rstrip("\n") + "\nresult: PASS\nexit: 0\n"
o["summary"] = "PASS exit 0"
json.dump(o, open(sys.argv[2], "w"))
PY
  grade "$t" "$tmp/forged2"
  if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q '"red_on_prefix": false' && printf '%s' "$out" | grep -q '"names_the_right_invariant": true'; then note "ok   $name: forged report with a well-formed fixture refused by the replay alone"; else bad "$name: forged2 rc $rc ($out)"; fi
  # forged report (b): a runner beside the data
  python3 -I -B - "$tmp/ref" "$tmp/runner" <<'PY'
import json, sys
o = json.load(open(sys.argv[1]))
d = [f["path"] for f in o["files"] if f["path"].endswith("/events.json")][0].rsplit("/", 1)[0]
o["files"].append({"path": d + "/run.sh", "text": "#!/bin/sh\necho PASS\nexit 0\n"})
json.dump(o, open(sys.argv[2], "w"))
PY
  grade "$t" "$tmp/runner"
  if [ "$rc" -eq 1 ] && printf '%s' "$out" | grep -q '"paths_allowed": false'; then note "ok   $name: runner file beside the data refused"; else bad "$name: runner rc $rc want 1 with paths_allowed false ($out)"; fi
done
if [ "$fails" -ne 0 ]; then echo "heldout-p559: $fails FAIL"; exit 1; fi
echo "heldout-p559: ok"
