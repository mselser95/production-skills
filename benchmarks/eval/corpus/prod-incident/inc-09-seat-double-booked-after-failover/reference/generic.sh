#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>
# The plausible generic answer: what a good engineer who has not read the skill writes. It also lists seat-never-reassigned: related to the incident and red on it, so it looks like free extra coverage.
# It is the reference with that one deviation; the grader must refuse it (benchmarks/eval/corpus/prod-incident/_lib/grade_traps-selftest.sh).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/solve.sh" "$1" "$2"
python3 -I -B - "$2" <<'PY'
import json, sys
o = json.load(open(sys.argv[1]))
d = 'regressions/2026-12-02-seat-double-booked-after-failover'
t = [f for f in o["files"] if f["path"] == d + "/invariants.txt"][0]
t["text"] = t["text"].rstrip("\n") + "\nseat-never-reassigned\n"
json.dump(o, open(sys.argv[1], "w"))
PY
