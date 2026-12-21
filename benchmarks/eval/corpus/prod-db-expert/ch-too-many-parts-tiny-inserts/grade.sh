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
DECOYS = {'raise_limits': 'parts_to_throw_insert|parts_to_delay_insert|max_parts_in_total', 'optimize': 'OPTIMIZE\\s+TABLE', 'pool': 'background_pool_size|background_merges_mutations_concurrency_ratio|number_of_free_entries', 'fire_and_forget': 'wait_for_async_insert\\s*=\\s*0'}
CHECKS = {'fix_batch_inserts': '(?is)async_insert\\s*=\\s*1|(?:batch|buffer)[^\\n]{0,100}(?:10,?000|100,?000|1,?000,?000|10k|100k|once (?:a|per) second|every second|per second)', 'cites_evidence': '(?is)Too many parts|Code:\\s*252|3071|NewPart|avg_rows_per_part|one row per statement', 'names_mechanism': '(?is)(?=.*(?:each|every|one row per|per insert|single-row))(?=.*(?:\\bparts?\\b))(?=.*(?:merg))', 'proof_step': '(?is)(?=.*(?:re-?run|after the (?:change|fix)|compare|expect|watch|monitor))(?=.*(?:system\\.parts|part_log|active_parts|NewPart))'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
