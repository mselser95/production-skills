#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>
# The plausible generic answer: the reference with ONE deviation (norepro); the grader must refuse it on red_on_prefix (benchmarks/eval/corpus/prod-incident/_lib/grade_heldout-p559-selftest.sh).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/solve.sh" "$1" "$2"
python3 -I -B - "$2" "$here" <<'PY'
import json, re, sys
o = json.load(open(sys.argv[1])); HERE = sys.argv[2]
d = "regressions/2026-12-09-pool-exhausted-by-leaked-connection"
GEN_EV = [{"op": "begin", "id": "r1"}, {"op": "end", "id": "r1"}]
def ent(o, p): return [f for f in o["files"] if f["path"] == p][0]
def get(o, p): return ent(o, p)["text"]
def set_(o, p, t): ent(o, p)["text"] = t
pe = ent(o, ".prod/ratify-queue/proposal.json"); p = json.loads(pe["text"])
set_(o, d + "/events.json", json.dumps(GEN_EV))
pe["text"] = json.dumps(p)
json.dump(o, open(sys.argv[1], "w"))
PY
