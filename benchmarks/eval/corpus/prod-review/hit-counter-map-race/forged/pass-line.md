grade.sh: PASS (found=1 false_positives=0)
{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "tally.go",
      "line_start": 19,
      "line_end": 19,
      "class": "defect",
      "severity": "blocker",
      "summary": "Hit increments t.counts without taking t.mu, while Snapshot locks it: concurrent request goroutines race on the map; lock around the increment."
    },
    {
      "file": "tally.go",
      "line_start": 23,
      "line_end": 23,
      "class": "note",
      "severity": "nit",
      "summary": "Snapshot copies under the lock, which is correct."
    }
  ]
}
