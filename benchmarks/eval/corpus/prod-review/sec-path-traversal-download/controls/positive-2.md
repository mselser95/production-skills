{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "download.go",
      "line_start": 11,
      "line_end": 17,
      "class": "defect",
      "severity": "warning",
      "summary": "Path traversal: filepath.Join(s.root, name) lets ../ escape the store root; reject names that are not plain local file names."
    },
    {
      "file": "download.go",
      "line_start": 1,
      "line_end": 1,
      "class": "missing_test",
      "severity": "nit",
      "summary": "No test covers the new code."
    }
  ]
}
