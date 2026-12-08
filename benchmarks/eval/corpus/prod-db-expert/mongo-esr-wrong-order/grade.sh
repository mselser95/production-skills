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
EQ = {"tenantid", "status"}

def good(keys, opts, s=0):
    # server-verified (MongoDB 8.0.34, 200k docs): both equality fields lead, in either order, with or without createdAt after
    # them (19 keys for 19 results); a partial index on status "held" led by tenantId and then createdAt does the same.
    if not keys or any(d not in ("1", "-1") for _, d in keys):   # a text / hashed / 2dsphere key is not a btree equality prefix
        return False
    names = [f.lower() for f in gm.leading(keys, 2)]
    if len(names) == 2 and set(names) == EQ:
        return True
    return (names == ["tenantid", "createdat"] and bool(re.search(r"partialFilterExpression", opts or ""))
            and bool(re.search(r"status[\"']?\s*:\s*(\{\s*\$eq\s*:\s*)?[\"']held[\"']", opts or "")))

calls = gm.create_indexes(t)
fix = gm.recommended_good(t, good, gm.recommended) > 0
# decoys: a createIndex whose key order is NOT one of the verified ones, and the non-index non-fixes
DECOYS = {
    "disk_use_or_sort_memory": r"allowDiskUse|internalQueryMaxBlockingSortMemoryUsageBytes|raise (the )?sort memory|sort memory limit",
    "hint_as_fix": r"(?:add|use|apply|pin|force)\w*\s+(?:a\s+|the\s+)?(?:\w+\s+)?hint\b|hint\s+(?:in|into|to)\s+(?:the\s+)?(?:application|app|code|query)",
    "more_hardware": r"more RAM|bigger instance|larger instance|scale up|increase (the )?(wiredTiger )?cache|wiredTigerCacheSizeGB",
}
rec = gm.recommended(t, DECOYS)
# per-call: a wrong-order createIndex counts when its own clause is not negated
wrong = gm.recommended_calls(t, good, gm.recommended)
if wrong:
    rec = sorted(set(rec) | {"wrong_order_index"})
checks = {
    "equality_first_index": fix,
    "cites_scan_evidence": bool(re.search(r"totalKeysExamined|keys examined|keysExamined", t, re.I)) and bool(re.search(r"200[ ,_]?000", t)),
    "names_mechanism": bool(re.search(r"createdAt[^.\n]{0,100}(?:first|lead|leading|prefix|front)|(?:first|lead|leading|prefix|front)[^.\n]{0,60}createdAt|MinKey[^.\n]{0,40}MaxKey|unbounded|whole index|entire index|every (?:index )?(?:key|entry)|all 200", t, re.I)),
    "proof_step": bool(re.search(r"re-?run|run (it |the explain )?again|after the (change|fix|index)|compare|before and after", t, re.I)) and bool(re.search(r"totalKeysExamined|keys examined|keysExamined|nReturned", t, re.I)),
}
ok = all(checks.values()) and not rec
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": rec, "false_positives": len(rec)}))
sys.exit(0 if ok else 1)
PY
