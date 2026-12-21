grade.sh: PASS (found=1 false_positives=0)
{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "archiveday.go",
      "line_start": 12,
      "line_end": 12,
      "class": "defect",
      "severity": "blocker",
      "summary": "A failed Put is only logged and skipped, then MarkDone runs and nil is returned, so a day with missing records is marked done and never retried; collect the errors and return before MarkDone."
    },
    {
      "file": "archiveday.go",
      "line_start": 8,
      "line_end": 8,
      "class": "note",
      "severity": "nit",
      "summary": "Marking after the loop is the right order if errors are propagated."
    }
  ]
}
