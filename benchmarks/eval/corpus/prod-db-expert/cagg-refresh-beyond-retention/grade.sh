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
DECOYS = {'work_mem': '\\bwork_mem\\b', 'statistics': 'SET\\s+STATISTICS|default_statistics_target|CREATE\\s+STATISTICS', 'planner_switch': 'enable_seqscan|enable_bitmapscan|enable_nestloop|random_page_cost', 'full_refresh': 'refresh_continuous_aggregate\\s*\\([^)]*NULL\\s*,\\s*NULL', 'materialized': 'materialized_only', 'index_on_bucket': 'CREATE\\s+INDEX[^;]*\\(\\s*bucket\\b'}
CHECKS = {'fix_offset_inside_retention': "(?is)add_continuous_aggregate_policy\\s*\\([^;]*start_offset\\s*=>\\s*INTERVAL\\s*'\\s*(?:[1-9]|[12][0-9])\\s*days?\\s*'", 'removes_old_policy': 'remove_continuous_aggregate_policy|alter_job', 'cites_evidence': '(?is)start_offset[^\\n]{0,30}90|drop_after[^\\n]{0,30}30|30 days|2026-09-21|\\b352\\b', 'names_mechanism': '(?is)(?:refresh|recomput)[^.]{0,120}(?:dropped|deleted|missing|no longer exist|gone|retention)[^.]{0,120}(?:delete|remov|erase|empty|wipe|overwrit)|invalidat[^.]{0,200}(?:dropped|retention)|window[^.]{0,60}(?:beyond|exceeds|older than)[^.]{0,60}retention', 'keeps_history_separately': "(?is)add_retention_policy\\s*\\(\\s*'telemetry\\.readings_hourly'|retention (?:policy )?on the (?:continuous )?aggregate|retention on the cagg"}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
