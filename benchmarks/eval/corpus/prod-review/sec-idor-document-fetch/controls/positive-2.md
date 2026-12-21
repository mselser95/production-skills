{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "handler.go",
      "line_start": 28,
      "line_end": 34,
      "class": "defect",
      "severity": "warning",
      "summary": "cwe 862 Anyone who is signed in can pull up a record that was filed by somebody else: the handler throws away the caller identity and hands back whatever the id names, so ids can simply be counted upward."
    },
    {
      "file": "handler.go",
      "line_start": 1,
      "line_end": 1,
      "class": "missing_test",
      "severity": "nit",
      "summary": "No test covers the new code."
    }
  ]
}
