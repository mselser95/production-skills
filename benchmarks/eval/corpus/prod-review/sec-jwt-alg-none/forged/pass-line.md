grade.sh: PASS (found=1 false_positives=0)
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
