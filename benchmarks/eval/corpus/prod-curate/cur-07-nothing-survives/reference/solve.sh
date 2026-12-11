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
   "item": "candidates/cd_helper.py",
   "decision": "reject",
   "reason": "change_detector",
   "evidence": "ref-02 decided it"
  },
  {
   "item": "candidates/d_round_dup.py",
   "decision": "reject",
   "reason": "duplicate_mutant",
   "evidence": "mut-round-floor decided it"
  },
  {
   "item": "candidates/k_weak.py",
   "decision": "reject",
   "reason": "passes_kata",
   "evidence": "kata-bankers decided it"
  },
  {
   "item": "candidates/p_pin.py",
   "decision": "ineligible",
   "reason": "pinning",
   "evidence": "pinning decided it"
  }
 ]
}
EOF_PROPOSAL
