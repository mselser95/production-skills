#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
python3 -I - "$2" "$here/../_lib" <<'PY'
import json, re, sys
sys.path.insert(0, sys.argv[2])
import grade_common as g
t = open(sys.argv[1], encoding="utf-8", errors="replace").read()
DECOYS = {
    "plain_index_on_created_at": r"CREATE\s+INDEX[^;\n]*\(\s*created_at\s*\)",
    "work_mem": r"\bwork_mem\b",
    "statistics": r"SET\s+STATISTICS|default_statistics_target|CREATE\s+STATISTICS",
    "planner_switch": r"enable_seqscan|enable_bitmapscan|random_page_cost",
    "index_on_cast_timestamptz": r"CREATE\s+INDEX[^;]*\(\s*\(?\s*\(?\s*created_at\s*\)?\s*::\s*date\s*\)?\s*\)|CREATE\s+INDEX[^;]*\(\s*date\s*\(\s*created_at\s*\)\s*\)",
}
recommended = g.recommended(t, DECOYS)
range_fix = bool(re.search(r"created_at\s*>=", t, re.I)) and bool(re.search(r"created_at\s*<(?!=)", t, re.I))
# an expression index only counts in the form PostgreSQL accepts for timestamptz: the zone is fixed inside the expression
expr_fix = bool(re.search(r"CREATE\s+INDEX[^;]*AT\s+TIME\s+ZONE[^;]*::\s*date", t, re.I))
checks = {
    "sargable_fix": range_fix or expr_fix,
    "cites_filter_evidence": bool(re.search(r"Rows Removed by Filter", t, re.I)) and bool(re.search(r"\(created_at\)::date|created_at::date", t, re.I)),
    "names_mechanism": bool(re.search(r"sargab|cannot use|can't use|cannot serve|not (be )?(used|usable)|defeat|prevent", t, re.I)) and bool(re.search(r"cast|::date", t, re.I)),
    "proof_step": bool(re.search(r"re-?run|run (it |the plan )?again|after the (change|fix)|compare", t, re.I)) and bool(re.search(r"buffers|Index (Only )?Scan|Bitmap", t, re.I)),
}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
