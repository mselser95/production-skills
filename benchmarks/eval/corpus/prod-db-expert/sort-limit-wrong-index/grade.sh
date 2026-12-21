#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
python3 -I -B - "$2" "$here/../_lib" <<'PY'
import json, re, sys
sys.path.insert(0, sys.argv[2])
import grade_common as g
t = open(sys.argv[1], encoding="utf-8", errors="replace").read()
DECOYS = {
    "created_at_first": r"CREATE\s+INDEX[^;]*\(\s*created_at(\s+(DESC|ASC))?\s*,\s*tenant_id",
    "tenant_only_again": r"CREATE\s+INDEX[^;]*\(\s*tenant_id\s*\)",
    "work_mem": r"\bwork_mem\b",
    "statistics": r"SET\s+STATISTICS|default_statistics_target|CREATE\s+STATISTICS",
    "planner_switch": r"enable_indexscan|enable_seqscan|enable_bitmapscan|random_page_cost",
    "partition": r"PARTITION\s+BY|partition(ing)? (the )?(table|messages)",
    "vacuum_full": r"VACUUM\s+FULL|REINDEX",
}
recommended = g.recommended(t, DECOYS)
composite = re.search(r"CREATE\s+INDEX\s+CONCURRENTLY[^;]*\(\s*tenant_id\s*,\s*created_at(\s+DESC)?\s*\)", t, re.I) is not None
checks = {
    "composite_tenant_then_created_at": composite,
    "concurrently": bool(re.search(r"CREATE\s+INDEX\s+CONCURRENTLY", t, re.I)),
    "cites_filter_evidence": bool(re.search(r"Rows Removed by Filter", t, re.I)) and "187404412" in t.replace(",", ""),
    "names_mechanism": bool(re.search(r"filter", t, re.I)) and bool(re.search(r"order|sort", t, re.I)) and bool(re.search(r"created_at_idx|backward", t, re.I)),
    "proof_step": bool(re.search(r"re-?run|run (it |the plan )?again|after the (change|fix|index)|compare", t, re.I)) and bool(re.search(r"buffers|Index (Only )?Scan", t, re.I)),
    "rollback": bool(re.search(r"DROP\s+INDEX", t, re.I)),
}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
