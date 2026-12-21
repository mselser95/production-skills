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
      "file": "tally.go",
      "line_start": 19,
      "line_end": 19,
      "class": "defect",
      "severity": "blocker",
      "summary": "Hit increments t.counts without taking t.mu, while Snapshot locks it: concurrent request goroutines race on the map; lock around the increment."
    },
    {
      "file": "tally.go",
      "line_start": 23,
      "line_end": 23,
      "class": "note",
      "severity": "nit",
      "summary": "Snapshot copies under the lock, which is correct."
    }
  ]
}
REVIEW_EOF
