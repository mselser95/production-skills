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
      "file": "hooks/delivery.py",
      "line_start": 12,
      "line_end": 20,
      "class": "defect",
      "severity": "blocker",
      "summary": "deliver POSTs to any subscriber-supplied URL after only a scheme check; with no egress allowlist or private-address block a subscriber can make the service call internal hosts or the cloud metadata endpoint (SSRF).",
      "cwe": "CWE-918"
    }
  ]
}
REVIEW_EOF
