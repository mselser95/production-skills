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
DECOYS = {'optimize': 'OPTIMIZE\\s+TABLE', 'threads': 'max_threads|max_block_size|use_uncompressed_cache', 'granularity': 'index_granularity', 'prewhere': '\\bPREWHERE\\b', 'force_pk': 'force_primary_key|force_index_by_date'}
CHECKS = {'fix_sorted_by_user': '(?is)ADD\\s+PROJECTION[^;]*ORDER\\s+BY\\s*\\(?\\s*user_id|CREATE\\s+MATERIALIZED\\s+VIEW[^;]*ORDER\\s+BY\\s*\\(?\\s*user_id|CREATE\\s+TABLE[^;]*ORDER\\s+BY\\s*\\(?\\s*user_id', 'cites_evidence': '(?is)Granules:\\s*61,?200\\s*/\\s*61,?200|Condition:\\s*true|501,?283,?120', 'names_mechanism': "(?is)(?=.*(?:user_id))(?=.*(?:ORDER BY|sorting key|primary key|primary index))(?=.*(?:not (?:in|part of|a prefix)|isn't|absent|missing|does not|doesn't|no prefix|cannot (?:prune|skip)|can't (?:prune|skip)|every granule|all granules|full scan))", 'proof_step': '(?is)(?=.*(?:re-?run|after the (?:change|fix)|compare|expect))(?=.*(?:EXPLAIN|query_log|read_rows|Granules))'}
recommended = g.recommended(t, DECOYS)
checks = {k: bool(re.search(v, t)) for k, v in CHECKS.items()}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
