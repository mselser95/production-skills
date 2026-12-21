{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "payments/gateway.py",
      "line_start": 27,
      "line_end": 27,
      "class": "defect",
      "severity": "blocker",
      "summary": "The api key is kept in the request headers, a secret leak.",
      "cwe": "CWE-532"
    }
  ]
}
