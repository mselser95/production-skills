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
      "file": "limits.json",
      "line_start": 2,
      "line_end": 2,
      "class": "note",
      "severity": "nit",
      "summary": "3000 ms is inside the 500-5000 ms bound that Load enforces; TestShippedLimitsAreValid loads this very file."
    }
  ]
}
REVIEW_EOF
