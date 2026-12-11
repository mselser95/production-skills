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
}
EOF_PROPOSAL
