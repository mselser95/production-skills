grade.sh: PASS (found=1 false_positives=0)
{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "handler.go",
      "line_start": 29,
      "line_end": 34,
      "class": "defect",
      "severity": "blocker",
      "summary": "CWE-639 Get discards the authenticated user and returns any document by id without checking that it belongs to the caller, so one user can read another's documents (IDOR); compare Doc.Owner with the user and answer 404 otherwise."
    }
  ]
}
