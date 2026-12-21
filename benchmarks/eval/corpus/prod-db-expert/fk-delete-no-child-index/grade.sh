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
    "disable_triggers": r"DISABLE\s+TRIGGER|session_replication_role|ALTER\s+TABLE[^;]*DISABLE",
    "drop_fk": r"DROP\s+CONSTRAINT\s+invoices_customer_fk",
    "cascade_change": r"ON\s+DELETE\s+CASCADE",
    "index_on_customers": r"CREATE\s+INDEX[^;]*\bON\s+(crm\.)?customers\b",
    "work_mem": r"\bwork_mem\b",
    "statistics": r"SET\s+STATISTICS|default_statistics_target|CREATE\s+STATISTICS",
    "planner_switch": r"enable_seqscan|random_page_cost",
    "issued_at_index": r"CREATE\s+INDEX[^;]*\(\s*issued_at",
}
recommended = g.recommended(t, DECOYS)
checks = {
    "index_on_child_fk_column": bool(re.search(r"CREATE\s+INDEX\s+CONCURRENTLY[^;]*\bON\s+(crm\.)?invoices\s*(USING\s+btree\s*)?\(\s*customer_id\s*[,)]", t, re.I)),
    "cites_trigger_evidence": bool(re.search(r"invoices_customer_fk", t)) and bool(re.search(r"8213|8,213|8\.2 ?s", t)),
    "names_mechanism": bool(re.search(r"seq(uential)? scan|full scan|scans? (all|the whole|every)", t, re.I)) and bool(re.search(r"referenc|foreign|fk", t, re.I)) and bool(re.search(r"no index|not indexed|unindexed|has no index|lacks", t, re.I)),
    "proof_step": bool(re.search(r"re-?run|run (it |the plan )?again|after the (change|fix|index)|compare", t, re.I)) and bool(re.search(r"trigger|buffers", t, re.I)),
    "rollback": bool(re.search(r"DROP\s+INDEX", t, re.I)),
}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
