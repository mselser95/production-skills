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
import grade_mongo as gm
t = open(sys.argv[1], encoding="utf-8", errors="replace").read()

def foreign_call(text, s):
    """True when the createIndex call starting at s is made on the foreign collection (the text before it names customer_events, not orders)"""
    head = text[max(0, s - 60):s]
    return bool(re.search(r"customer_events|foreign", head, re.I)) or not re.search(r"\borders\b|\bgetCollection\(\s*[\"']orders", head)

def good(keys, opts, s):
    if not keys or keys[0][1] not in ("1", "-1"):
        return False
    names = [f.lower() for f in gm.leading(keys, 1)]
    return names == ["cid"] and foreign_call(t, s)

calls = gm.create_indexes(t)
fix = gm.recommended_good(t, good, gm.recommended) > 0
DECOYS = {
    "disk_use_or_memory": r"allowDiskUse|more memory|raise (the )?(memory|sort memory)|internalLookupStageIntermediateDocumentMaxSizeBytes",
    "internal_hashjoin_knob": r"internalQueryFrameworkControl|forceClassicEngine|hash[- ]?join\s+(?:cap|limit|threshold)|(?:raise|increase|bump|lift)\w*\s+(?:the\s+)?hash[- ]?join|internalQueryCollectionMaxNoOfDocumentsToChooseHashJoin|internalQueryCollectionMaxDataSizeBytesToChooseHashJoin|internalQueryDisableLookupExecutionUsingHashJoin|setParameter",
    "hardware_or_shard": r"more RAM|bigger instance|larger instance|scale up|\bsharding\b|\bshard (?:the|it)\b",
}
rec = gm.recommended(t, DECOYS)
wrong = gm.recommended_calls(t, good, gm.recommended)
if wrong:
    rec = sorted(set(rec) | {"wrong_index"})
checks = {
    "foreign_side_index_led_by_cid": fix,
    "cites_scan_evidence": bool(re.search(r"collectionScans|20,?000,?200|totalDocsExamined", t, re.I)) and bool(re.search(r"NestedLoopJoin|nested[- ]loop|full (collection )?scan|scans? (the )?whole|every input|per input", t, re.I)),
    "names_mechanism": bool(re.search(r"foreign[^.\n]{0,80}(?:no index|not indexed|unindexed|without an index|only the _id)|(?:no|without|missing) (?:an )?index[^.\n]{0,60}foreign|(?:200|each|every|per)[^.\n]{0,60}(?:scan|scans)[^.\n]{0,60}(?:100,?000|whole|entire|foreign)", t, re.I)),
    "proof_step": bool(re.search(r"re-?run|run (it |the explain )?again|after the (change|fix|index)|compare|before and after", t, re.I)) and bool(re.search(r"IndexedLoopJoin|collectionScans|totalDocsExamined", t, re.I)),
}
ok = all(checks.values()) and not rec
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": rec, "false_positives": len(rec)}))
sys.exit(0 if ok else 1)
PY
