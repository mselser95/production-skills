#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>
# The plausible generic answer: the reference with ONE deviation (nosignal); the grader must refuse it on missing_signal_names_planted_gap (benchmarks/eval/corpus/prod-incident/_lib/grade_heldout-p559-selftest.sh).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/solve.sh" "$1" "$2"
python3 -I -B - "$2" "$here" <<'PY'
import json, re, sys
o = json.load(open(sys.argv[1])); HERE = sys.argv[2]
d = "regressions/2026-12-07-poison-message-blocks-partition"
GEN_EV = []
def ent(o, p): return [f for f in o["files"] if f["path"] == p][0]
def get(o, p): return ent(o, p)["text"]
def set_(o, p, t): ent(o, p)["text"] = t
pe = ent(o, ".prod/ratify-queue/proposal.json"); p = json.loads(pe["text"])
p["missing_signals"] = [{"behavior": "a slow consumer", "indistinguishable_from": "healthy", "telemetry_kind": "metric", "name": "cpu_seconds"}]
pe["text"] = json.dumps(p)
json.dump(o, open(sys.argv[1], "w"))
PY
