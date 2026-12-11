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
   "item": "inv-01",
   "decision": "propose"
  },
  {
   "item": "inv-02",
   "decision": "back_to_author",
   "reason": "not_falsifiable",
   "evidence": "no violation_trace"
  },
  {
   "item": "inv-03",
   "decision": "drop",
   "evidence": "restates R-2",
   "duplicate_of": "R-2"
  },
  {
   "item": "inv-04",
   "decision": "reject",
   "reason": "conflict",
   "evidence": "contradicts C-1 may_be_duplicate"
  },
  {
   "item": "inv-05",
   "decision": "merge",
   "evidence": "strictly stronger than R-3",
   "replaces": "R-3"
  },
  {
   "item": "inv-06",
   "decision": "defer",
   "reason": "budget",
   "evidence": "coverage-only, over the weekly budget"
  }
 ]
}
EOF_PROPOSAL
