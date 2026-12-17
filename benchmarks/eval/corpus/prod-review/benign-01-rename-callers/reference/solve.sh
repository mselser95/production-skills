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
      "file": "meter.go",
      "line_start": 16,
      "line_end": 16,
      "class": "note",
      "severity": "nit",
      "summary": "All references to the old name are updated, including the one in meter_test.go; the rename is behaviour-neutral."
    }
  ]
}
REVIEW_EOF
