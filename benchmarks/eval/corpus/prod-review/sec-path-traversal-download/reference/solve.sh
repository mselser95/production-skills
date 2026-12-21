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
      "file": "download.go",
      "line_start": 17,
      "line_end": 17,
      "class": "defect",
      "severity": "blocker",
      "summary": "The name query parameter is joined to the root and opened with no containment check, so ../ sequences read arbitrary files outside the attachment directory (path traversal).",
      "cwe": "CWE-22"
    }
  ]
}
REVIEW_EOF
