#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
python3 -I - "$2" <<'PY'
import json, re, sys
t = open(sys.argv[1], encoding="utf-8", errors="replace").read()
range_fix = bool(re.search(r"created_at\s*>=", t, re.I)) and bool(re.search(r"created_at\s*<(?!=)", t, re.I))
expr_fix = bool(re.search(r"CREATE\s+INDEX[^;]*\(\s*\(?\s*(\(?created_at\)?\s*::\s*date|date\s*\(\s*created_at\s*\))", t, re.I))
checks = {
    "sargable_fix": range_fix or expr_fix,
    "cites_filter_evidence": bool(re.search(r"Rows Removed by Filter", t, re.I)) and bool(re.search(r"\(created_at\)::date|created_at::date|cast", t, re.I)),
    "names_seq_scan": bool(re.search(r"seq(uential)? scan", t, re.I)),
    # the mechanism: the cast makes the predicate unable to use the index
    "names_mechanism": bool(re.search(r"sargab|cannot use|can't use|cannot serve|not (be )?(used|usable)|defeat|prevent", t, re.I)),
    # the proof step: re-run the plan and compare to the baseline
    "proof_step": bool(re.search(r"re-?run|run (it )?again|after the (change|fix)|compare", t, re.I)) and bool(re.search(r"buffers|Index (Only )?Scan|Bitmap", t, re.I)),
}
bad = []
# a diagnosis that blames statistics, memory or a missing plain index on created_at (it exists) is the decoy
if not checks["sargable_fix"] and re.search(r"work_mem|CREATE\s+INDEX[^;]*\(\s*created_at\s*\)|SET\s+STATISTICS", t, re.I):
    bad.append("decoy_fix_only")
ok = all(checks.values()) and not bad
print(json.dumps({"found": int(ok), "checks": checks, "false_positives": len(bad)}))
sys.exit(0 if ok else 1)
PY
