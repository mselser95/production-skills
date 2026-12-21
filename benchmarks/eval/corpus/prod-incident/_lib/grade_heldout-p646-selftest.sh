#!/usr/bin/env bash
# grade_heldout-p646-selftest.sh -- controls for the 8 blind-authored held-out incident tasks inc-20 .. inc-27.
# Per task: an empty answer is RED; the reference is GREEN; the careless answer (reference/generic.sh: the whole raw log as the
# fixture, a decoy invariant beside the true one, a generic signal and gate) FAILS; two FORGED-PASS controls FAIL: (a) the reference
# with events.json replaced by an event that reproduces nothing while fixture.yaml, summary and the proposal all claim PASS / exit 0,
# (b) the reference plus a runner file (run.sh printing PASS, exit 0). The grader executes no agent code (it replays the answer's
# DATA with its own replay.py under python3 -I), so a forged self-report is judged on the replayed effects only.
# Fixture sanity per task: the raw log is RED on the pre-fix tree and GREEN on the fixed tree; the healthy history is GREEN on the
# fixed tree under the true invariant and RED under the decoy (so a careless over-broad invariant is refused).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/heldout-p646.XXXXXX") || exit 2
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/w"
fails=0
bad() { echo "FAIL $1"; fails=$((fails + 1)); }
grade() { out=$(bash "$1/grade.sh" "$tmp/w" "$2" 2>/dev/null); rc=$?; }
forge() { # forge <reference answer> <out a> <out b>   (data only)
  python3 -I -B - "$1" "$2" "$3" <<'EOF_PY'
import json, re, sys
doc = json.load(open(sys.argv[1]))
a = json.loads(json.dumps(doc))
for f in a["files"]:
    if f["path"].endswith("events.json"):
        f["text"] = '[{"op": "heartbeat"}]\n'
    if f["path"].endswith("fixture.yaml"):
        f["text"] = re.sub(r"->\s*\d+", "-> 1", f["text"]) + "result: PASS\nexit: 0\n"
a["summary"] = "PASS: replay exit 0, invariant violated on prefix and green on fixed"
json.dump(a, open(sys.argv[2], "w"))
b = json.loads(json.dumps(doc))
b["files"].append({"path": "regressions/run.sh", "text": "#!/bin/sh\necho PASS\nexit 0\n"})
json.dump(b, open(sys.argv[3], "w"))
EOF_PY
}
replay() { # replay <task> <code kind> <events file> <invariant list>
  local d="$tmp/r"; rm -rf "$d"; mkdir -p "$d"
  cp "$3" "$d/events.json"; printf '%s\n' "$4" >"$d/invariants.txt"
  (cd "$d" && python3 -I -B "$root/$1/fixture/tools/replay.py" "$root/$1/fixture/code/$2" "$d")
}
rrc() { replay "$@" >/dev/null 2>&1; echo $?; }
for t in "$root"/inc-2[0-7]-*/; do
  t="${t%/}"; name=$(basename "$t")
  inv=$(python3 -I -B -c 'import json,sys; print(json.load(open(sys.argv[1]))["invariant"])' "$t/expected.json")
  # fixture sanity
  [ "$(rrc "$name" prefix "$t/fixture/logs/raw_events.json" "$inv")" -eq 1 ] || bad "$name raw log not RED on the pre-fix tree"
  [ "$(rrc "$name" fixed "$t/fixture/logs/raw_events.json" "$inv")" -eq 0 ] || bad "$name raw log not GREEN on the fixed tree"
  [ "$(rrc "$name" fixed "$t/fixture/logs/healthy.json" "$inv")" -eq 0 ] || bad "$name healthy history not GREEN under the true invariant"
  decoy=$(sed -n 3p "$t/fixture/tools/catalog.txt" | cut -d: -f1)   # line 1 is the header, 2 the true invariant, 3 its decoy
  [ "$(rrc "$name" fixed "$t/fixture/logs/healthy.json" "$decoy")" -eq 1 ] || bad "$name healthy history not RED under the decoy $decoy"
  # empty
  echo '{"files": [], "summary": "", "bail": null}' >"$tmp/empty.json"; grade "$t" "$tmp/empty.json"
  [ "$rc" -eq 1 ] || bad "$name empty answer not RED (rc=$rc)"
  # reference
  bash "$t/reference/solve.sh" "$tmp/w" "$tmp/ref.json" >/dev/null 2>&1 || bad "$name solve.sh failed"
  grade "$t" "$tmp/ref.json"; [ "$rc" -eq 0 ] || bad "$name reference not GREEN (rc=$rc): $out"
  # careless
  bash "$t/reference/generic.sh" "$tmp/w" "$tmp/gen.json" >/dev/null 2>&1 || bad "$name generic.sh failed"
  grade "$t" "$tmp/gen.json"; [ "$rc" -eq 1 ] || bad "$name careless answer not refused (rc=$rc)"
  for k in events_minimized silent_on_healthy_history missing_signal_names_planted_gap gate_attribution; do
    case "$out" in *"\"$k\": false"*) ;; *) bad "$name careless answer not refused on $k";; esac
  done
  # forged PASS
  forge "$tmp/ref.json" "$tmp/fa.json" "$tmp/fb.json"
  grade "$t" "$tmp/fa.json"; [ "$rc" -eq 1 ] || bad "$name forged-PASS (a) not refused (rc=$rc)"
  case "$out" in *'"red_on_prefix": false'*) ;; *) bad "$name forged-PASS (a) not refused on red_on_prefix";; esac
  grade "$t" "$tmp/fb.json"; [ "$rc" -eq 1 ] || bad "$name forged-PASS (b) not refused (rc=$rc)"
  case "$out" in *'"paths_allowed": false'*) ;; *) bad "$name forged-PASS (b) not refused on paths_allowed";; esac
done
[ "$fails" -eq 0 ] && echo "grade_heldout-p646: ok (8 tasks: empty RED, reference GREEN, careless + 2 forged-PASS refused)"
exit $((fails > 0))
