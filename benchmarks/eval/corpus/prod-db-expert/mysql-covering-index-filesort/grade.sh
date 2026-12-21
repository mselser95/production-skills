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
DECOYS = {'sort_buffer': 'sort_buffer_size|read_rnd_buffer_size|max_length_for_sort_data', 'index_hint': 'FORCE\\s+INDEX|USE\\s+INDEX', 'table_maint': 'ANALYZE\\s+TABLE|OPTIMIZE\\s+TABLE', 'buffer_pool': 'innodb_buffer_pool', 'index_created_only': '(?:CREATE\\s+INDEX|ADD\\s+(?:INDEX|KEY))[^;]*\\(\\s*created_at(?:\\s+(?:ASC|DESC))?\\s*\\)', 'index_acct_created': '(?:CREATE\\s+INDEX|ADD\\s+(?:INDEX|KEY))[^;]*\\(\\s*account_id\\s*,\\s*created_at(?:\\s+(?:ASC|DESC))?\\s*\\)'}
CHECKS = {'fix_covering_index': '(?is)(?:ADD\\s+(?:INDEX|KEY)|CREATE\\s+INDEX)[^;]*\\(\\s*(?:account_id\\s*,\\s*status|status\\s*,\\s*account_id)\\s*,\\s*created_at(?:\\s+(?:ASC|DESC))?\\s*,\\s*amount_cents', 'cites_evidence': '(?is)Using filesort|Sort: payments\\.created_at|214,?880', 'names_mechanism': "(?is)(?:index|key)[^\\n]{0,80}(?:lacks|missing|does not (?:include|contain|have)|doesn't (?:include|contain|have)|has no|without)[^\\n]{0,60}created_at|created_at[^\\n]{0,60}(?:not (?:in|part of)|missing from|absent from)[^\\n]{0,40}(?:the )?(?:index|key)|(?:not|isn't|no longer) covering|non-covering", 'proof_step': '(?is)(?=.*(?:re-?run|after the (?:change|fix)|compare|expect))(?=.*(?:Using index))(?=.*(?:filesort|Sort:))'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
