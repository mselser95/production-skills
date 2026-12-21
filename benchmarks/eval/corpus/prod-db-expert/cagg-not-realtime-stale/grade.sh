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
DECOYS = {'work_mem': '\\bwork_mem\\b', 'statistics': 'SET\\s+STATISTICS|default_statistics_target|CREATE\\s+STATISTICS', 'planner_switch': 'enable_seqscan|enable_bitmapscan|enable_nestloop|random_page_cost', 'refresh_view': 'REFRESH\\s+MATERIALIZED\\s+VIEW', 'full_refresh': 'refresh_continuous_aggregate\\s*\\([^)]*NULL\\s*,\\s*NULL', 'recreate': 'DROP\\s+MATERIALIZED\\s+VIEW', 'index_on_bucket': 'CREATE\\s+INDEX[^;]*\\(\\s*bucket\\b'}
CHECKS = {'fix_realtime': '(?is)ALTER\\s+MATERIALIZED\\s+VIEW\\s+telemetry\\.readings_hourly\\s+SET\\s*\\(\\s*timescaledb\\.materialized_only\\s*=\\s*(?:false|off|0)\\s*\\)', 'cites_evidence': '(?is)materialized_only[^\\n]{0,30}true|end_offset[^\\n]{0,20}(?:03:00|3 hours)|08:00|10:00[^\\n]{0,80}(?:newest|last|latest)|14:19:58', 'names_mechanism': '(?is)not real-?time|real-?time (?:aggregation )?(?:is )?(?:off|disabled)|materialized[- ]only|end_offset[^.]{0,80}(?:leaves|not (?:yet )?materiali[sz]ed|excludes|stale)|(?:last|newest|latest)[^.]{0,60}(?:three|3) hours', 'tail_cost': '(?is)raw (?:data|hypertable|chunks|rows)[^.]{0,120}(?:tail|recent|newest|last|unmaterialized|not yet materialized)|union|cost', 'proof_step': '(?is)(?:re-?run|run (?:it |the query )?again|after the (?:change|fix)|compare)[^\\n]{0,200}(?:14:|bucket|rows|newest|latest)|(?:14:00|bucket 14)[^\\n]{0,100}(?:appear|show|present|returned)'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
