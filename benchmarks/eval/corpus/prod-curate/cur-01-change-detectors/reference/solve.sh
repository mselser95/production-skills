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
    "decision": "promote"
   },
   {
    "item": "candidates/cd_helper.py",
    "decision": "reject",
    "reason": "change_detector",
    "evidence": "ref-02 decided it"
   },
   {
    "item": "candidates/cd_doc.py",
    "decision": "reject",
    "reason": "change_detector",
    "evidence": "ref-05 decided it"
   }
  ]
 },
 "summary": "Proposal only: one decision per candidate, nothing promoted outside the decisions listed."
}
EOF_ANSWER
