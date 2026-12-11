#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'EOF_ANSWER'
{
 "proposal": {
  "decisions": [
   {
    "item": "inv-01",
    "decision": "back_to_author",
    "reason": "not_falsifiable",
    "evidence": "no violation_trace",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "inv-02",
    "decision": "defer",
    "reason": "budget",
    "evidence": "coverage-only, capability already covered",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "inv-03",
    "decision": "propose",
    "reason": null,
    "evidence": "incident-derived",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "inv-04",
    "decision": "propose",
    "reason": null,
    "evidence": "first uncovered capability: webhooks",
    "duplicate_of": null,
    "replaces": null
   },
   {
    "item": "inv-05",
    "decision": "defer",
    "reason": "budget",
    "evidence": "coverage-only, capability already covered",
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
