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
      "file": "payments/gateway.py",
      "line_start": 43,
      "line_end": 43,
      "class": "defect",
      "severity": "blocker",
      "summary": "The error path logs the whole request, including the Authorization bearer header with the gateway api key and the card token, so credentials leak into the logs; log only the url, amount and error.",
      "cwe": "CWE-532"
    }
  ]
}
REVIEW_EOF
