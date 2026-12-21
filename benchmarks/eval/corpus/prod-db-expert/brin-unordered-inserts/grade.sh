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
DECOYS = {'work_mem': '\\bwork_mem\\b', 'statistics': 'SET\\s+STATISTICS|default_statistics_target|CREATE\\s+STATISTICS', 'planner_switch': 'enable_seqscan|enable_bitmapscan|enable_nestloop|random_page_cost', 'cluster': '\\bCLUSTER\\b|VACUUM\\s+FULL|pg_repack', 'brin_tuning': 'pages_per_range|brin_summarize|summarize', 'reindex': '\\bREINDEX\\b'}
CHECKS = {'fix_btree': '(?is)CREATE\\s+INDEX\\s+CONCURRENTLY\\s+(?:IF\\s+NOT\\s+EXISTS\\s+)?\\w+\\s+ON\\s+(?:ingest\\.)?events\\s*(?:USING\\s+btree\\s*)?\\(\\s*created_at\\b', 'cites_evidence': '(?is)correlation[^\\n]{0,30}0\\.02|0\\.0211|Rows Removed by Index Recheck|lossy|612,?4', 'names_mechanism': '(?is)(?:physical|heap) (?:order|layout|location)|not (?:physically )?(?:ordered|correlated|sorted|clustered)|(?:low|near[- ]zero|poor|no) correlation|mix(?:es|ed)? (?:many )?days|every range|ranges? (?:overlap|span)', 'proof_step': '(?is)(?:re-?run|run (?:it |the plan )?again|after the (?:change|fix)|compare)[^\\n]{0,200}(?:Index (?:Only )?Scan|buffers|Execution Time|Rows Removed)|(?:Index Scan|buffers)[^\\n]{0,100}(?:re-?run|after|expect|compare)'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
