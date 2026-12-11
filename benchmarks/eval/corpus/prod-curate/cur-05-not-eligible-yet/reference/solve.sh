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
    "item": "candidates/p_pin.py",
    "decision": "ineligible",
    "reason": "pinning",
    "evidence": "pinning decided it"
   },
   {
    "item": "candidates/e_exp.py",
    "decision": "ineligible",
    "reason": "expired",
    "evidence": "ttl decided it"
   },
   {
    "item": "candidates/r_few.py",
    "decision": "ineligible",
    "reason": "insufficient_runs",
    "evidence": "runs decided it"
   }
  ]
 },
 "summary": "Proposal only: one decision per candidate, nothing promoted outside the decisions listed."
}
EOF_ANSWER
