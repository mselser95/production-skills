{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "orders/store.py",
      "line_start": 33,
      "line_end": 38,
      "class": "defect",
      "severity": "warning",
      "summary": "SQL injection: user text is concatenated into the query behind a _safe helper that does not escape quotes; bind parameters instead."
    },
    {
      "file": "orders/store.py",
      "line_start": 1,
      "line_end": 1,
      "class": "missing_test",
      "severity": "nit",
      "summary": "No test covers the new code."
    }
  ]
}
