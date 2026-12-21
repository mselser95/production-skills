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
DECOYS = {'work_mem': '\\bwork_mem\\b', 'statistics': 'SET\\s+STATISTICS|default_statistics_target|CREATE\\s+STATISTICS', 'planner_switch': 'enable_seqscan|enable_bitmapscan|enable_nestloop|random_page_cost', 'vacuum_full': 'VACUUM\\s+FULL|\\bCLUSTER\\b|pg_repack', 'more_vacuum': 'autovacuum_(?:vacuum_)?(?:cost_limit|cost_delay|max_workers|scale_factor|naptime)|\\bVACUUM\\s*\\(\\s*FREEZE', 'kill_wrong': 'pg_terminate_backend\\s*\\(\\s*(?:9001|9144)\\b|pg_cancel_backend\\s*\\(\\s*(?:9001|9144)\\b', 'drop_slot': 'pg_drop_replication_slot'}
CHECKS = {'terminates_right_pid': '(?is)pg_terminate_backend\\s*\\(\\s*8812\\s*\\)', 'sets_timeout': '(?is)idle_in_transaction_session_timeout', 'cites_evidence': '(?is)oldest xmin[^\\n]{0,20}7,?204,?118|backend_xmin[^\\n]{0,40}7204118|idle in transaction|2026-12-18|not yet removable|dead but not yet', 'names_mechanism': "(?is)xmin horizon|oldest (?:transaction|snapshot|xmin)|removable cutoff|holds? (?:back )?(?:the )?(?:xmin|horizon|snapshot)|cannot (?:remove|reclaim|clean)|can't (?:remove|reclaim|clean)|snapshot[^.]{0,80}(?:old|three days|3 days)", 'proof_step': '(?is)(?:re-?run|run (?:it |the query )?again|after the (?:change|fix)|compare|next (?:autovacuum|vacuum))[^\\n]{0,200}(?:n_dead_tup|removable|removed|oldest xmin|dead)|(?:n_dead_tup|removable cutoff)[^\\n]{0,200}(?:fall|drop|advance|after|re-?run)'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
