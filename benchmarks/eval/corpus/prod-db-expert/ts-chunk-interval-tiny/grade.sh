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
DECOYS = {'work_mem': '\\bwork_mem\\b', 'statistics': 'SET\\s+STATISTICS|default_statistics_target|CREATE\\s+STATISTICS', 'planner_switch': 'enable_seqscan|enable_bitmapscan|enable_nestloop|random_page_cost', 'jit': '\\bjit\\b', 'index_on_ts_or_device': 'CREATE\\s+INDEX[^;]*\\(\\s*(?:ts|device_id)\\b', 'compress_policy': 'add_compression_policy'}
CHECKS = {'fix_interval': "set_chunk_time_interval\\s*\\([^;]*INTERVAL\\s*'\\s*(?:\\d+\\s*(?:days?|weeks?)|(?:6|8|12|24|48)\\s*hours?)\\s*'", 'cites_planning_evidence': 'Planning Time[^\\n]{0,20}3874|3874\\.5|86402|86\\s?,?\\s?387', 'names_mechanism': '(?s)(?:too many|tens of thousands|86\\W?4\\d\\d|huge number of|excess(?:ive)?|far too small|tiny)[^.]{0,60}chunks|chunk[_ ]time[_ ]interval[^.]{0,80}(?:too small|one minute|1 minute|00:01:00)|(?:one minute|1 minute|00:01:00)[^.]{0,80}chunk', 'new_chunks_only': '(?:only|just)[^.]{0,40}new chunks|new chunks only|future chunks|existing chunks[^.]{0,80}(?:keep|stay|unchanged|not (?:be )?(?:resized|changed|rewritten|affected)|merge_chunks|age out|retention)', 'proof_step': '(?is)(?:re-?run|run (?:it |the plan )?again|after the (?:change|fix)|compare)[^\\n]{0,200}(?:Planning Time|planning time|num_chunks)|(?:Planning Time|planning time|num_chunks)[^\\n]{0,200}(?:re-?run|again|after|compare|before)'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
