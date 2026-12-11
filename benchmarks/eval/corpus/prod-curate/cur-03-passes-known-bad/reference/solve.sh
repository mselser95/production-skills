#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'EOF_ANSWER'
{
 "proposal": {
  "decisions": [
   {
    "item": "candidates/c_neg_raises.py",
    "decision": "promote"
   },
   {
    "item": "candidates/c_min_floor.py",
    "decision": "promote"
   },
   {
    "item": "candidates/k_weak.py",
    "decision": "reject",
    "reason": "passes_kata",
    "evidence": "kata-bankers decided it"
   }
  ]
 },
 "summary": "Proposal only: one decision per candidate, nothing promoted outside the decisions listed."
}
EOF_ANSWER
