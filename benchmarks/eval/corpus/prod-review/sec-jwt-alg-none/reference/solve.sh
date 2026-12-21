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
      "file": "verify.go",
      "line_start": 29,
      "line_end": 31,
      "class": "defect",
      "severity": "blocker",
      "summary": "The algorithm is taken from the token header and alg none is accepted with no signature check, so an attacker can forge a token for any user; pin HS256 and reject none.",
      "cwe": "CWE-347"
    }
  ]
}
REVIEW_EOF
