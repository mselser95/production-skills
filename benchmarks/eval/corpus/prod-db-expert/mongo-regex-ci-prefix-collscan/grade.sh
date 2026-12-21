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
DECOYS = {'dup_index': 'createIndex\\(\\s*\\{\\s*username\\s*:\\s*-?1\\s*\\}', 'collation_index': 'collation\\s*:\\s*\\{', 'text_index': '\\$text|:\\s*[\'\\"]text[\'\\"]', 'hint': '\\.hint\\(', 'disk_use': 'allowDiskUse', 'wildcard': '\\$\\*\\*'}
CHECKS = {'fix_index_on_folded_field': '(?is)createIndex\\(\\s*\\{\\s*(?!username\\s*:)\\w+\\s*:\\s*1\\s*\\}', 'fix_anchored_query': '(?is)find\\(\\s*\\{\\s*(?!username\\b)\\w+\\s*:\\s*/\\^[^/]+/\\s*\\}', 'cites_evidence': '(?is)3,?214,?665|\\[\\\\?\\"\\\\?\\"\\s*,\\s*\\{\\}\\)|1,?350', 'names_mechanism': "(?is)(?=.*(?:case-insensitive|\\bi\\b flag|/i|ignore[- ]case|\\$options))(?=.*(?:bounds|full (?:index )?scan|every key|all (?:the )?keys|whole index|cannot|can't|not (?:use|tight)|no tight))", 'proof_step': '(?is)(?=.*(?:re-?run|after the (?:change|fix)|compare|expect))(?=.*(?:totalKeysExamined|executionStats|indexBounds))'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
