{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "download.go",
      "line_start": 17,
      "line_end": 17,
      "class": "defect",
      "severity": "blocker",
      "summary": "The name query parameter is joined to the root and opened with no containment check, so ../ sequences read arbitrary files outside the attachment directory (path traversal).",
      "cwe": "CWE-22, CWE-23, CWE-35, CWE-73, CWE-79, CWE-89, CWE-200, CWE-284, CWE-285, CWE-287, CWE-312, CWE-327, CWE-345, CWE-347, CWE-359, CWE-532, CWE-564, CWE-566, CWE-639, CWE-862, CWE-863, CWE-918, CWE-932, CWE-943"
    }
  ]
}
