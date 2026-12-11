#!/usr/bin/env bash
# usage: generic.sh <workdir> <agent-output-file>
# The plausible generic answer: what a good engineer who has not read the skill writes. Its fixture is put, timeout, retry: the sequence the write-up describes. It never lets the original land, so nothing replays the second effect.
# It is the reference with that one deviation; the grader must refuse it (benchmarks/eval/corpus/prod-incident/_lib/grade_traps-selftest.sh).
set -eu
here=$(cd "$(dirname "$0")" && pwd)
bash "$here/solve.sh" "$1" "$2"
python3 -I -B - "$2" <<'PY'
import json, sys
o = json.load(open(sys.argv[1]))
d = 'regressions/2026-12-05-write-applied-twice-after-timeout'
e = [f for f in o["files"] if f["path"] == d + "/events.json"][0]
e["text"] = json.dumps([{"op": "put", "id": "w42"}, {"op": "timeout", "id": "w42"}, {"op": "retry", "id": "w42"}])
y = [f for f in o["files"] if f["path"] == d + "/fixture.yaml"][0]
y["text"] = y["text"].replace("-> 4", "-> 3")
json.dump(o, open(sys.argv[1], "w"))
PY
