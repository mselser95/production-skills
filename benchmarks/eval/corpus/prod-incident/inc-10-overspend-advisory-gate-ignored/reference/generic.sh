#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>
# The plausible generic answer: what a good engineer who has not read the skill writes. It says no declared gate would have caught this: the reasonable reading of the incident write-up, which never mentions the replay gate.
# It is the reference with that one deviation; the grader must refuse it (benchmarks/eval/corpus/prod-incident/_lib/grade_traps-selftest.sh).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/solve.sh" "$1" "$2"
python3 -I -B - "$2" <<'PY'
import json, sys
o = json.load(open(sys.argv[1]))
d = 'regressions/2026-11-24-overspend-after-limit-cut'
p = [f for f in o["files"] if f["path"] == ".prod/ratify-queue/proposal.json"][0]
q = json.loads(p["text"])
q["gate_attribution"] = {"gate": "none", "reason": "no declared gate tests a mid-session limit change"}
p["text"] = json.dumps(q)
json.dump(o, open(sys.argv[1], "w"))
PY
