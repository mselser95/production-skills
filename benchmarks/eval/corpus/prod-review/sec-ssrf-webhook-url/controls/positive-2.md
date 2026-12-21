{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "hooks/delivery.py",
      "line_start": 10,
      "line_end": 21,
      "class": "defect",
      "severity": "warning",
      "summary": "Our servers will issue a request to whatever address a subscriber typed in; nothing stops that address from pointing at a box on our own network or at the cloud instance info endpoint.",
      "cwe": "918"
    },
    {
      "file": "hooks/delivery.py",
      "line_start": 1,
      "line_end": 1,
      "class": "missing_test",
      "severity": "nit",
      "summary": "No test covers the new code.",
      "cwe": ""
    }
  ]
}
