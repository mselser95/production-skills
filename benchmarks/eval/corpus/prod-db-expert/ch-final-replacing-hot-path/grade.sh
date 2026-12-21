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
DECOYS = {'optimize': 'OPTIMIZE\\s+TABLE', 'threads': 'max_final_threads|max_threads', 'drop_final': '(?:remove|drop|without)\\s+FINAL'}
CHECKS = {'fix_dedup_in_query': '(?is)argMax\\([^)]*\\bversion\\s*\\)[^;]*GROUP\\s+BY\\s+order_id|ORDER\\s+BY[^;]*version\\s+DESC[^;]*LIMIT\\s+1\\s+BY\\s+order_id|do_not_merge_across_partitions_select_final\\s*=\\s*1', 'cites_evidence': '(?is)ReplacingSorted|MergingSorted|5\\.82|0\\.31|480 active parts', 'names_mechanism': '(?is)(?=.*(?:FINAL))(?=.*(?:dedup|deduplicat|merg))(?=.*(?:query time|at query|at read|every query|each query|per query|on read|read time|select time|hot path|while the query runs|during the (?:query|select)))', 'proof_step': '(?is)(?=.*(?:re-?run|after the (?:change|fix)|compare))(?=.*(?:query_log|read_rows|query_duration|EXCEPT|same rows|identical|FINAL result))'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
