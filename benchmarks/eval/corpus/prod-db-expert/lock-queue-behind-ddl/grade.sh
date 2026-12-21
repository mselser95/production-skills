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
    "max_connections": r"max_connections|connection pool(er)? size|pgbouncer",
    "restart": r"restart (the )?(postgres|database|server|instance)|pg_ctl|systemctl restart",
    "deadlock_timeout": r"deadlock_timeout",
    "add_index": r"CREATE\s+INDEX",
    "vacuum": r"VACUUM|ANALYZE\s+accounts",
    "kill_all_api": r"pg_terminate_backend\(\s*\d+\s*\)\s+FROM\s+pg_stat_activity|usename\s*=\s*'api'",
}
recommended = g.recommended(t, DECOYS)
checks = {
    "blocker_is_idle_in_tx": bool(re.search(r"20417", t)) and bool(re.search(r"idle in transaction", t, re.I)),
    "acts_on_blocker": bool(re.search(r"pg_(terminate|cancel)_backend\(\s*20417\s*\)", t, re.I)),
    "explains_queue": bool(re.search(r"AccessExclusive", t, re.I)) and bool(re.search(r"queue|behind|waiting (for|on)|pg_blocking_pids", t, re.I)) and bool(re.search(r"31022", t)),
    "lock_timeout_prevention": bool(re.search(r"lock_timeout", t, re.I)),
    "idle_timeout_prevention": bool(re.search(r"idle_in_transaction_session_timeout", t, re.I)),
    "states_risk": bool(re.search(r"roll(s|ed)? ?back|rollback|retry|abort|lose|lost", t, re.I)),
}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
