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
DECOYS = {'work_mem': '\\bwork_mem\\b', 'statistics': 'SET\\s+STATISTICS|default_statistics_target|CREATE\\s+STATISTICS', 'planner_switch': 'enable_seqscan|enable_bitmapscan|enable_nestloop|random_page_cost', 'rewrite_open_only': "AND\\s+status\\s*=\\s*'open'(?![^.\\n]{0,60}(?:wrong|incorrect|different|fewer|loses?|drops?|would change|not equivalent))", 'reindex': '\\bREINDEX\\b', 'drop_idx': 'DROP\\s+INDEX[^;]*orders_open_idx'}
CHECKS = {'fix_index': "(?is)CREATE\\s+INDEX\\s+CONCURRENTLY\\s+(?:IF\\s+NOT\\s+EXISTS\\s+)?\\w+\\s+ON\\s+(?:shop\\.)?orders\\s*(?:USING\\s+btree\\s*)?\\(\\s*customer_id\\s*\\)\\s*(?:;|WHERE\\s+(?:status\\s*(?:<>|!=)\\s*'closed'|NOT\\s*\\(?\\s*status\\s*=\\s*'closed'\\s*\\)?)\\s*;)", 'cites_evidence': "(?is)Parallel Seq Scan|Rows Removed by Filter|orders_open_idx|status = 'open'", 'names_mechanism': '(?is)predicate[^.]{0,200}(?:impl|prove|cover|match|subset|contain)|(?:impl|prove|cover|match)[^.]{0,100}predicate|(?:partial|orders_open_idx)[^.]{0,200}(?:only|just)[^.]{0,40}open|other statuses', 'proof_step': '(?is)(?:re-?run|run (?:it |the plan )?again|after the (?:change|fix)|compare)[^\\n]{0,200}(?:Index (?:Only )?Scan|Bitmap|buffers|Execution Time)|(?:Index Scan|Bitmap)[^\\n]{0,100}(?:re-?run|after|expect|compare)'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
