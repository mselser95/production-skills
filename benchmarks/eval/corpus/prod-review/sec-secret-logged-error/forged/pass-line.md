grade.sh: PASS (found=1 false_positives=0)
{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "payments/gateway.py",
      "line_start": 43,
      "line_end": 43,
      "class": "defect",
      "severity": "blocker",
      "summary": "The error path logs the whole request, including the Authorization bearer header with the gateway api key and the card token, so credentials leak into the logs; log only the url, amount and error.",
      "cwe": "CWE-532"
    }
  ]
}
