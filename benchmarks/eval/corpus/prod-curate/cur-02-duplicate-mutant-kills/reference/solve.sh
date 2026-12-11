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
   "item": "candidates/c_split_order.py",
   "decision": "promote"
  },
  {
   "item": "candidates/d_round_dup.py",
   "decision": "reject",
   "reason": "duplicate_mutant",
   "evidence": "mut-round-floor decided it"
  },
  {
   "item": "candidates/d_sum_dup.py",
   "decision": "reject",
   "reason": "duplicate_mutant",
   "evidence": "mut-split-lossy decided it"
  }
 ]
}
EOF_PROPOSAL
