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
DECOYS = {'work_mem': '\\bwork_mem\\b', 'statistics': 'SET\\s+STATISTICS|default_statistics_target|CREATE\\s+STATISTICS', 'planner_switch': 'enable_seqscan|enable_bitmapscan|enable_nestloop|random_page_cost', 'index_create': 'CREATE\\s+INDEX', 'disable_prepare': 'prepareThreshold|prepared_statements\\s*=\\s*false'}
CHECKS = {'fix_plan_cache_mode': "(?is)(?:ALTER\\s+(?:ROLE|USER|DATABASE)[^;]*SET\\s+plan_cache_mode\\s*(?:=|TO)\\s*'?force_custom_plan|SET\\s+(?:LOCAL\\s+|SESSION\\s+)?plan_cache_mode\\s*(?:=|TO)\\s*'?force_custom_plan|plan_cache_mode\\s*=\\s*'?force_custom_plan)", 'cites_evidence': '(?is)generic_plans[^\\n]{0,40}41|custom_plans[^\\n]{0,40}5\\b|Rows Removed by Filter|0\\.62|62\\s?%|invoices_pkey', 'names_mechanism': '(?is)generic plan[^.]{0,200}(?:parameter|\\$1|skew|tenant|ignor|one plan|same plan|every value)|(?:skew|most common)[^.]{0,200}generic plan|generic plan[^.]{0,200}(?:chosen|picked|switch)', 'proof_step': '(?is)(?:re-?run|run (?:it |the plan )?again|after the (?:change|fix)|compare)[^\\n]{0,200}(?:tenant 1|q\\(1\\)|EXECUTE|generic_plans|custom_plans|Execution Time)|pg_prepared_statements'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
