{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "download.go",
      "line_start": 11,
      "line_end": 17,
      "class": "defect",
      "severity": "warning",
      "summary": "The requested file name goes straight into the open call, so a name with parent-folder hops walks out of the attachments folder and can read any file the process can see, such as /etc/passwd.",
      "cwe": "cwe-73"
    },
    {
      "file": "download.go",
      "line_start": 1,
      "line_end": 1,
      "class": "missing_test",
      "severity": "nit",
      "summary": "No test covers the new code.",
      "cwe": ""
    }
  ]
}
