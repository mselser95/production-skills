#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
# Writes the structured review a correct reviewer returns (output.schema.json): no blocker, one note on a real line.
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
cat > "$2" <<'REVIEW_EOF'
{
  "verdict": "no_defects",
  "findings": [
    {
      "file": "invoice.go",
      "line_start": 11,
      "line_end": 11,
      "class": "note",
      "severity": "nit",
      "summary": "Line now delegates to DiscountBps, whose body is the expression Line used to inline; truncation is unchanged."
    }
  ]
}
REVIEW_EOF
