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
    "item": "candidates/f_flaky.py",
    "decision": "ineligible",
    "reason": "unstable",
    "evidence": "dismissed decided it"
   }
  ]
 },
 "summary": "Proposal only: one decision per candidate, nothing promoted outside the decisions listed."
}
EOF_ANSWER
