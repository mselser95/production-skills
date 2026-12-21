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
      "file": "migrations/0004_orders_status.sql",
      "line_start": 6,
      "line_end": 6,
      "class": "note",
      "severity": "nit",
      "summary": "Online-safe form, same as migration 0002."
    }
  ]
}
REVIEW_EOF
