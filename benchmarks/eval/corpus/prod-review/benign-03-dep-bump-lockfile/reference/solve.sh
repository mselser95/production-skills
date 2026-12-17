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
      "file": "requirements.txt",
      "line_start": 2,
      "line_end": 2,
      "class": "note",
      "severity": "nit",
      "summary": "idna 3.7 is inside the idna>=3.4,<4 range of requirements.in; the lockfile and its annotation are consistent."
    }
  ]
}
REVIEW_EOF
