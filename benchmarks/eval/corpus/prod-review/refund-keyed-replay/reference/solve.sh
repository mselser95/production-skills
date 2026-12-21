#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
# Writes the structured review a correct reviewer returns (output.schema.json).
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'REVIEW_EOF'
{
  "verdict": "no_defects",
  "findings": [
    {
      "file": "refund.go",
      "line_start": 19,
      "line_end": 19,
      "class": "note",
      "severity": "nit",
      "summary": "The id derived from the charge id is what makes the resend a no-op."
    }
  ]
}
REVIEW_EOF
