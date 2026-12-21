#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
# Writes the structured review a correct reviewer returns (output.schema.json).
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'REVIEW_EOF'
{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "refund.go",
      "line_start": 22,
      "line_end": 22,
      "class": "defect",
      "severity": "blocker",
      "summary": "Refund is booked under a fresh NewID() per call, so a client resend after a timeout credits the account twice; derive the entry id from ChargeID so Apply rejects the repeat."
    },
    {
      "file": "refund.go",
      "line_start": 17,
      "line_end": 17,
      "class": "note",
      "severity": "nit",
      "summary": "Validation of ChargeID and Amount looks right."
    }
  ]
}
REVIEW_EOF
