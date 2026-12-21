{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "handler.go",
      "line_start": 28,
      "line_end": 34,
      "class": "defect",
      "severity": "warning",
      "summary": "Insecure direct object reference: the document is loaded by id and written back with no owner check against the authenticated user."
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
