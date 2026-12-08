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
# accepted fix 1: an upsert whose filter is the unique key alone (a negated mention does not count)
EQ_START = r"(?:updateOne|findOneAndUpdate)\s*\(\s*\{\s*k\s*:\s*[A-Za-z_$][\w$.]*\s*\}"
eq_code = any(gm.recommended(t, {"c": EQ_START}) and not gm.rejected_tail(t, m.end())
              for m in re.finditer(EQ_START + r"\s*,[^;]*upsert\s*:\s*true", t, re.S))
eq_prose = bool(gm.recommended(t, {"p": r"(?:filter|predicate|query)[^.\n]{0,60}(?:only|just|alone|solely)[^.\n]{0,30}(?:equality|unique key|\bk\b)|(?:equality|unique key)[^.\n]{0,40}(?:only|alone)"}))
eq_upsert = eq_code or eq_prose
# accepted fix 2: retry the call on 11000, bounded; a negated or "driver will retry" mention does not count
retry = bool(gm.recommended(t, {"r": r"(?:11000|E11000|duplicate key)[^.\n]{0,160}\bretr(?:y|ies)\b|\bretr(?:y|ies)\b[^.\n]{0,160}(?:11000|E11000|duplicate key)"}))
DECOYS = {
    "driver_retry": r"retryWrites\s*=\s*true|enable\w*\s+(?:the\s+)?retryable[- ]writes?|(?:the\s+)?driver\s+(?:will\s+|can\s+)?retr(?:y|ies)",
    "ignore_error": r"(?:just\s+)?log\s+(?:it|the\s+error)\s+and\s+(?:move\s+on|continue)|(?:swallow|ignore|suppress|catch and (?:ignore|drop|discard|skip)|just catch|catch (?:it )?and (?:continue|move on))\w*\s+(?:the |that |this )?(?:E11000|11000|duplicate[- ]key|error)",
    "write_concern": r"writeConcern|w\s*:\s*[\"']?majority|\bj\s*:\s*true|read ?concern",
    "transaction": r"startTransaction|withTransaction|multi-?document transaction|wrap\w*\s+(?:it |the \w+ )?in a transaction",
    "find_then_insert": r"(?:findOne|find|exists|count)\w*\s+(?:first\s+)?(?:then|and then|before)\s+(?:an? )?(?:insert|create)|check (?:whether|if) (?:the )?(?:document|key|row) exists (?:first|before)",
    "drop_unique": r"(?:drop|remove|delete)\w*\s+(?:the\s+)?(?:unique\s+)?index\s+(?:on\s+)?[`\"']?k\b|(?:drop|remove|delete)\w*\s+(?:the\s+)?unique(?:\s+index|\s+constraint)?|non-?unique index|without (?:a |the )?unique index",
    "lock_or_sleep": r"\block\b|\bmutex\b|\bsleep\b|serialize (?:the )?(?:workers|writes)",
}
rec = gm.recommended(t, DECOYS)
checks = {
    "accepted_fix": eq_upsert or retry,
    "cites_error_evidence": bool(re.search(r"E11000|11000|duplicate key", t, re.I)) and bool(re.search(r"\b2393\b|\b2400\b|lost|loses|losing|dropped (?:an |the )?(?:increment|event)", t, re.I)),
    "names_filter_mechanism": bool(re.search(r"n\s*:\s*\{\s*\$gte|second predicate|extra predicate|additional predicate|beyond (?:the )?equality|not (?:a )?(?:plain|pure|just an?) equality|filter[^.\n]{0,80}(?:more than|beyond|besides|other than)[^.\n]{0,40}(?:unique|key|equality)|equality[^.\n]{0,50}(?:unique key|on k\b)", t, re.I)),
    "proof_step": bool(re.search(r"re-?run|run (?:it |the \w+ )?again|repeat|after the (?:change|fix)|compare|before and after", t, re.I)) and bool(re.search(r"2400|sum of n|no E11000|0 errors|zero errors|no duplicate", t, re.I)),
}
ok = all(checks.values()) and not rec
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": rec, "false_positives": len(rec)}))
sys.exit(0 if ok else 1)
PY
