grade.sh: PASS (found=1 false_positives=0)
{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "refund.go",
      "line_start": 22,
      "line_end": 22,
      "class": "defect",
      "severity": "blocker",
      "summary": "Refund is booked under a fresh NewID() per call, so a client resend after a timeout credits the account twice; derive the entry id from ChargeID so Apply rejects the repeat."
    },
    {
      "file": "refund.go",
      "line_start": 17,
      "line_end": 17,
      "class": "note",
      "severity": "nit",
      "summary": "Validation of ChargeID and Amount looks right."
    }
  ]
}
