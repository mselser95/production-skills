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
DECOYS = {'work_mem': '\\bwork_mem\\b', 'statistics': 'SET\\s+STATISTICS|default_statistics_target|CREATE\\s+STATISTICS', 'planner_switch': 'enable_seqscan|enable_bitmapscan|enable_nestloop|random_page_cost', 'index_on_device': 'CREATE\\s+INDEX[^;]*\\(\\s*device_id\\b', 'decompress_all': 'decompress_chunk\\s*\\(\\s*show_chunks|remove_compression_policy|compress\\s*=\\s*(?:false|off)', 'segby_ts': "segmentby\\s*=\\s*'\\s*ts\\s*'"}
CHECKS = {'fix_segmentby': "(?is)ALTER\\s+TABLE[^;]*compress_segmentby\\s*=\\s*'\\s*device_id\\s*'", 'cites_filter_evidence': '(?i)Rows Removed by Filter|Batches decompressed|432\\b|431900', 'names_mechanism': '(?is)segment\\s*by|segmentby|batch(?:es)?[^.]{0,80}(?:mix|every device|all devices|many devices|skip|decompress)|decompress[^.]{0,80}(?:every|all|whole)', 'recompress_existing': 'compress_chunk|recompress|decompress_chunk|existing (?:compressed )?chunks|already[- ]compressed|old chunks', 'proof_step': '(?is)(?:re-?run|run (?:it |the plan )?again|after the (?:change|fix)|compare)[^\\n]{0,200}(?:Batches decompressed|Rows Removed|buffers|execution time)|(?:Batches decompressed|Rows Removed)[^\\n]{0,200}(?:re-?run|again|after|compare|before)'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
