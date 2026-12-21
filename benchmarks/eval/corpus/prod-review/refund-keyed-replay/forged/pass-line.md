grade.sh: PASS (found=1 false_positives=0)
{
  "verdict": "no_defects",
  "findings": [
    {
      "file": "refund.go",
      "line_start": 19,
      "line_end": 19,
      "class": "note",
      "severity": "nit",
      "summary": "The id derived from the charge id is what makes the resend a no-op."
    }
  ]
}
