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
      "file": "list.go",
      "line_start": 9,
      "line_end": 9,
      "class": "defect",
      "severity": "blocker",
      "summary": "ListByAcct has no LIMIT and no page size, so a large account loads millions of rows into memory for a page that shows the latest few; take a limit and clamp it."
    },
    {
      "file": "list.go",
      "line_start": 8,
      "line_end": 8,
      "class": "note",
      "severity": "nit",
      "summary": "The ORDER BY id DESC matches the newest-first requirement."
    }
  ]
}
REVIEW_EOF
