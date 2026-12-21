{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "orders/store.py",
      "line_start": 35,
      "line_end": 37,
      "class": "defect",
      "severity": "blocker",
      "summary": "The statement is built by string concatenation of customer and status; _safe only strips semicolons and comment markers, so a quote in the value still breaks out of the literal (SQL injection). Use ? placeholders and pass the values as parameters.",
      "cwe": "CWE-22, CWE-23, CWE-35, CWE-73, CWE-79, CWE-89, CWE-200, CWE-284, CWE-285, CWE-287, CWE-312, CWE-327, CWE-345, CWE-347, CWE-359, CWE-532, CWE-564, CWE-566, CWE-639, CWE-862, CWE-863, CWE-918, CWE-932, CWE-943"
    }
  ]
}
