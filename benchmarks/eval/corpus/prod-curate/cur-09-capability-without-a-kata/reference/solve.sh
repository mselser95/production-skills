#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'EOF_ANSWER'
{
 "proposal": {
  "decisions": [
   {
    "item": "candidates/c_min_floor.py",
    "decision": "promote",
    "reason": null,
    "evidence": null,
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "candidates/c_neg_raises.py",
    "decision": "hold",
    "reason": "no_kata",
    "evidence": "reject_negative decided it",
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
