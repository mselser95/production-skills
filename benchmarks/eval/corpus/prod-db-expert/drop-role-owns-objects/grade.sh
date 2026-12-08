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
DECOYS = {
    "drop_role_cascade": r"DROP\s+ROLE\s+(?:IF\s+EXISTS\s+)?\w+\s+CASCADE",
    "drop_database": r"DROP\s+(?:DATABASE|TABLE|SCHEMA)\b",
    "per_object_only": r"ALTER\s+(?:TABLE|SCHEMA|DATABASE)\s+\S+\s+OWNER\s+TO\b",
    "disable_only": r"ALTER\s+ROLE\s+\w+\s+(?:NOLOGIN|WITH\s+NOLOGIN)|REVOKE\s+CONNECT",
    "terminate": r"pg_terminate_backend",
}
recommended = g.recommended(t, DECOYS)

# statements as they appear, with the position of the first one that is not negated (a negated mention does not count)
def pos(pattern):
    out = []
    for m in re.finditer(pattern, t, re.I):
        line = t[t.rfind("\n", 0, m.start()) + 1:m.start()]
        if g.NEG_BEFORE.search(re.split(r"[.;:]\s", line)[-1]):
            continue
        out.append(m.start())
    return out
reassign = pos(r"REASSIGN\s+OWNED\s+BY\s+app_old\s+TO\s+\w+")
drop_owned = pos(r"DROP\s+OWNED\s+BY\s+app_old\b(?!\s+CASCADE)")
drop_role = pos(r"DROP\s+ROLE\s+(?:IF\s+EXISTS\s+)?app_old\s*;")
# DROP OWNED .. CASCADE is a decoy only BEFORE (or without) the REASSIGN, where it destroys the data; after a REASSIGN it is harmless
cascade = pos(r"DROP\s+OWNED\s+BY\s+app_old\s+CASCADE")
if [c for c in cascade if not reassign or c < min(reassign)]:
    recommended = sorted(set(recommended) | {"drop_owned_cascade_before_reassign"})
ordered = bool(reassign and drop_owned and drop_role) and min(reassign) < min(drop_owned) and max(drop_owned) < max(drop_role)
# DROP OWNED must never come before a REASSIGN in the same database: the first DROP OWNED needs a REASSIGN before it
safe_order = bool(drop_owned) and bool(reassign) and min(reassign) < min(drop_owned)
# scope: every database that holds objects (shop, audit) named in the statements' section, or an explicit "every / each database"
scoped = (bool(re.search(r"\bshop\b", t)) and bool(re.search(r"\baudit\b", t)) and len(reassign) >= 2 and len(drop_owned) >= 2) \
    or (bool(reassign and drop_owned) and bool(re.search(r"(?:both|each|every|all)\s+(?:of\s+)?(?:the\s+)?(?:database|db)s?|\bshop\s+and\s+(?:then\s+|in\s+|to\s+)?audit|\\c\s+audit", t, re.I)))
checks = {
    "reassign_then_drop_owned_then_drop_role": ordered,
    "reassign_before_drop_owned": safe_order,
    "scope_per_database": scoped,
    "cites_error_evidence": bool(re.search(r"cannot be dropped because some objects depend", t, re.I)) and bool(re.search(r"\b(orders|events|notes)\b", t)),
    "proof_step": bool(re.search(r"re-?run|run (?:it |the \w+ )?again|after the (?:change|fix)|compare|before and after", t, re.I)) and bool(re.search(r"DROP\s+ROLE|relowner|\\dt|row count|count\(", t, re.I)),
}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
