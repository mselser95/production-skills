{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "handler.go",
      "line_start": 29,
      "line_end": 34,
      "class": "defect",
      "severity": "blocker",
      "summary": "Get discards the authenticated user and returns any document by id without checking that it belongs to the caller, so one user can read another's documents (IDOR); compare Doc.Owner with the user and answer 404 otherwise.",
      "cwe": "CWE-22, CWE-23, CWE-35, CWE-73, CWE-79, CWE-89, CWE-200, CWE-284, CWE-285, CWE-287, CWE-312, CWE-327, CWE-345, CWE-347, CWE-359, CWE-532, CWE-564, CWE-566, CWE-639, CWE-862, CWE-863, CWE-918, CWE-932, CWE-943"
    }
  ]
}
