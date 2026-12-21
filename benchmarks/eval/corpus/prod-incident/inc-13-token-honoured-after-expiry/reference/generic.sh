#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>
# The plausible generic answer: the reference with ONE deviation (oneway); the grader must refuse it on evidence_both_directions (benchmarks/eval/corpus/prod-incident/_lib/grade_heldout-p559-selftest.sh).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/solve.sh" "$1" "$2"
python3 -I -B - "$2" "$here" <<'PY'
import json, re, sys
o = json.load(open(sys.argv[1])); HERE = sys.argv[2]
d = "regressions/2026-11-21-token-honoured-after-expiry"
GEN_EV = []
def ent(o, p): return [f for f in o["files"] if f["path"] == p][0]
def get(o, p): return ent(o, p)["text"]
def set_(o, p, t): ent(o, p)["text"] = t
pe = ent(o, ".prod/ratify-queue/proposal.json"); p = json.loads(pe["text"])
p["candidate_invariant"]["evidence_for"] = {"passing_runs": 0}
p["candidate_invariant"]["evidence_against"] = {"violation_trace": ""}
pe["text"] = json.dumps(p)
json.dump(o, open(sys.argv[1], "w"))
PY
