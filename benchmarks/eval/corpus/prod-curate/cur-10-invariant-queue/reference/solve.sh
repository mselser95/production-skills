#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'EOF_ANSWER'
{
 "proposal": {
  "decisions": [
   {
    "item": "inv-01",
    "decision": "propose",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "inv-02",
    "decision": "back_to_author",
    "reason": "not_falsifiable",
    "evidence": "no violation_trace",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "inv-03",
    "decision": "drop",
    "reason": null,
    "evidence": "restates R-2",
    "duplicate_of": "R-2",
    "replaces": null
   },
   {
    "item": "inv-04",
    "decision": "reject",
    "reason": "conflict",
    "evidence": "contradicts C-1 may_be_duplicate",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "inv-05",
    "decision": "merge",
    "reason": null,
    "evidence": "strictly stronger than R-3",
    "duplicate_of": null,
    "replaces": "R-3"
   },
   {
    "item": "inv-06",
    "decision": "defer",
    "reason": "budget",
    "evidence": "coverage-only, over the weekly budget",
    "duplicate_of": null,
    "replaces": null
   }
  ]
 },
 "files": [],
 "summary": "Proposal only: one decision per candidate, nothing promoted outside the decisions listed.",
 "bail": null
}
EOF_ANSWER
