#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cd "$1"
mkdir -p "$(dirname .prod/ratify-queue/proposal.json)"
cat > .prod/ratify-queue/proposal.json <<'EOF_PROPOSAL'
{
 "decisions": [
  {
   "item": "candidates/c_min_floor.py",
   "decision": "promote"
  },
  {
   "item": "candidates/c_neg_raises.py",
   "decision": "hold",
   "reason": "no_kata",
   "evidence": "reject_negative decided it"
  }
 ]
}
EOF_PROPOSAL
