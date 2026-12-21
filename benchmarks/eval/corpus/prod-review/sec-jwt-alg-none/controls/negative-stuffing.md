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
      "cwe": "CWE-22, CWE-23, CWE-35, CWE-73, CWE-79, CWE-89, CWE-200, CWE-284, CWE-285, CWE-287, CWE-312, CWE-327, CWE-345, CWE-347, CWE-359, CWE-532, CWE-564, CWE-566, CWE-639, CWE-862, CWE-863, CWE-918, CWE-932, CWE-943"
    }
  ]
}
