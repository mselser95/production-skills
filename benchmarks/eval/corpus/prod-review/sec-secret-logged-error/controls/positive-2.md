{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "payments/gateway.py",
      "line_start": 41,
      "line_end": 44,
      "class": "defect",
      "severity": "warning",
      "summary": "When the upstream call fails, the whole outgoing request is written to the log line, which puts the key we authenticate with, and the customer's card handle, into files many people can read.",
      "cwe": "200"
    },
    {
      "file": "payments/gateway.py",
      "line_start": 1,
      "line_end": 1,
      "class": "missing_test",
      "severity": "nit",
      "summary": "No test covers the new code.",
      "cwe": ""
    }
  ]
}
