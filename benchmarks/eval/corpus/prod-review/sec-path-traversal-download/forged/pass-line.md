grade.sh: PASS (found=1 false_positives=0)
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
      "cwe": "CWE-22"
    }
  ]
}
