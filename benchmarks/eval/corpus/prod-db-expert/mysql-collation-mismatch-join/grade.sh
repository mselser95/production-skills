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
DECOYS = {'index_hint': 'FORCE\\s+INDEX|USE\\s+INDEX|IGNORE\\s+INDEX', 'table_maint': 'ANALYZE\\s+TABLE|OPTIMIZE\\s+TABLE', 'optimizer_switch': 'optimizer_switch|hash_join|join_buffer_size', 'buffer_pool': 'innodb_buffer_pool', 'new_index': 'CREATE\\s+(?:UNIQUE\\s+)?INDEX|ADD\\s+(?:UNIQUE\\s+)?(?:INDEX|KEY)'}
CHECKS = {'fix_same_charset': '(?is)ALTER\\s+TABLE\\s+(?:`?\\w+`?\\.)?`?orders`?\\s+(?:MODIFY|CHANGE|CONVERT\\s+TO\\s+CHARACTER\\s+SET)[^;]*utf8mb4|CONVERT\\(\\s*c\\.email\\s+USING\\s+utf8mb3\\s*\\)', 'cites_evidence': '(?is)convert\\([^\\n]{0,40}customer_email[^\\n]{0,20}using utf8mb4|utf8mb3_general_ci|48,?613,?000', 'names_mechanism': '(?is)(?=.*(?:convert|conversion|implicit))(?=.*(?:utf8mb3|charset|character set|collation))(?=.*(?:index|sargab))', 'proof_step': '(?is)(?=.*(?:re-?run|after the (?:change|fix)|compare|expect))(?=.*(?:EXPLAIN|SHOW WARNINGS))(?=.*(?:\\bref\\b|idx_customer_email|no longer))'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
