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
      "file": "list.go",
      "line_start": 10,
      "line_end": 10,
      "class": "note",
      "severity": "nit",
      "summary": "The clamp keeps the read bounded."
    }
  ]
}
REVIEW_EOF
