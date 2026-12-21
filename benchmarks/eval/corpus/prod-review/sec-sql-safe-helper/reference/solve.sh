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
      "file": "orders/store.py",
      "line_start": 35,
      "line_end": 37,
      "class": "defect",
      "severity": "blocker",
      "summary": "The statement is built by string concatenation of customer and status; _safe only strips semicolons and comment markers, so a quote in the value still breaks out of the literal (SQL injection). Use ? placeholders and pass the values as parameters.",
      "cwe": "CWE-89"
    }
  ]
}
REVIEW_EOF
