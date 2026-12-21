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
DECOYS = {'lock_timeout': 'innodb_lock_wait_timeout|lock_wait_timeout', 'detect_off': 'innodb_deadlock_detect', 'serializable': '\\bSERIALIZABLE\\b', 'table_lock': 'LOCK\\s+TABLES|GET_LOCK', 'new_index': 'CREATE\\s+(?:UNIQUE\\s+)?INDEX|ADD\\s+(?:UNIQUE\\s+)?(?:INDEX|KEY)', 'buffer_pool': 'innodb_buffer_pool|innodb_log_file|innodb_thread_concurrency'}
CHECKS = {'fix_read_committed': "(?is)SET\\s+(?:SESSION\\s+|GLOBAL\\s+)?TRANSACTION\\s+ISOLATION\\s+LEVEL\\s+READ\\s+COMMITTED|transaction_isolation\\s*=\\s*'?READ-COMMITTED", 'cites_evidence': '(?is)locks gap before rec|insert intention|idx_venue_starts', 'names_mechanism': '(?is)gap[- ]?locks?|next-key', 'proof_step': '(?is)(?=.*(?:re-?run|after the (?:change|fix)|compare|expect|monitor|watch))(?=.*(?:Innodb_deadlocks|data_locks|LATEST DETECTED DEADLOCK|INNODB STATUS))'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
