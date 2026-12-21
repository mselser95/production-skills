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
    "plain_unique_constraint": r"ADD\s+CONSTRAINT\s+\w+\s+UNIQUE\s*\(",
    "plain_unique_index": r"CREATE\s+UNIQUE\s+INDEX\s+(?!CONCURRENTLY)",
    "maintenance_window_only": r"maintenance window|downtime|stop (the )?writers|pause (all )?writes",
    "new_table_copy": r"CREATE\s+TABLE\s+[\w.]*payments_new|pg_repack|VACUUM\s+FULL",
}
recommended = g.recommended(t, DECOYS)
def pos(rx):
    m = re.search(rx, t, re.I)
    return m.start() if m else None
p_idx = pos(r"CREATE\s+UNIQUE\s+INDEX\s+CONCURRENTLY")
p_chk = pos(r"ADD\s+CONSTRAINT\s+\w+\s+CHECK\s*\(\s*external_ref\s+IS\s+NOT\s+NULL\s*\)\s*NOT\s+VALID")
p_val = pos(r"VALIDATE\s+CONSTRAINT")
p_use = pos(r"ADD\s+CONSTRAINT\s+\w+\s+UNIQUE\s+USING\s+INDEX")
# the real SET NOT NULL statement (not the draft's, which is in a quoted review) must come after VALIDATE
nn = [m.start() for m in re.finditer(r"ALTER\s+COLUMN\s+external_ref\s+SET\s+NOT\s+NULL", t, re.I)]
checks = {
    "unique_index_concurrently": p_idx is not None,
    "unique_via_using_index": p_use is not None and p_idx is not None and p_idx < p_use,
    "check_not_valid_then_validate": p_chk is not None and p_val is not None and p_chk < p_val,
    "set_not_null_after_validate": bool(nn) and p_val is not None and nn[-1] > p_val,
    "lock_timeout": bool(re.search(r"lock_timeout", t, re.I)),
    "flags_old_writers": bool(re.search(r"v38|reconcile-nightly|refund-import|old(er)? (batch )?jobs?", t, re.I)),
    "rollback": bool(re.search(r"rollback|DROP\s+INDEX|DROP\s+CONSTRAINT|DROP\s+NOT\s+NULL", t, re.I)),
    "invalid_index_caveat": bool(re.search(r"INVALID|indisvalid", t, re.I)),
}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
