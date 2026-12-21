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
      "file": "migrations/0004_orders_status.sql",
      "line_start": 4,
      "line_end": 4,
      "class": "defect",
      "severity": "blocker",
      "summary": "CREATE INDEX without CONCURRENTLY locks writes on the hot orders table for the whole build; use CREATE INDEX CONCURRENTLY with the no-transaction directive as migration 0002 does."
    },
    {
      "file": "migrations/0004_orders_status.sql",
      "line_start": 3,
      "line_end": 3,
      "class": "note",
      "severity": "nit",
      "summary": "The constant-default ADD COLUMN is metadata-only on PostgreSQL 16."
    }
  ]
}
REVIEW_EOF
