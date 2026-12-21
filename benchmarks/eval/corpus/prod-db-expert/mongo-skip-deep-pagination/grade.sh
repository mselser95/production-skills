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
DECOYS = {'new_index': 'createIndex\\(|ensureIndex\\(', 'disk_use': 'allowDiskUse', 'hint': '\\.hint\\(', 'max_time': 'maxTimeMS', 'bigger_cache': 'wiredTigerCacheSizeGB|cacheSizeGB'}
CHECKS = {'fix_keyset': '(?is)find\\(\\s*\\{[^;]*\\$or\\s*:[^;]*createdAt\\s*:\\s*\\{\\s*\\$lt[^;]*_id\\s*:\\s*\\{\\s*\\$lt[^;]*\\}\\s*\\)\\s*\\.sort\\(\\s*\\{[^}]*\\}\\s*\\)\\s*\\.limit\\(', 'cites_evidence': '(?is)totalKeysExamined[^\\n]{0,20}900,?020|totalDocsExamined[^\\n]{0,20}900,?020|900,?020|\\"stage\\"\\s*:\\s*\\"SKIP\\"|executionTimeMillis[^\\n]{0,10}4,?210', 'names_mechanism': '(?is)skip[^\\n]{0,200}(?:examin|discard|walk|read|scan|fetch)|(?:examin|discard|walk|read|scan|fetch)[^\\n]{0,200}skip', 'proof_step': '(?is)(?=.*(?:re-?run|after the (?:change|fix)|compare|expect))(?=.*(?:totalKeysExamined|totalDocsExamined|executionStats|nReturned))'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
