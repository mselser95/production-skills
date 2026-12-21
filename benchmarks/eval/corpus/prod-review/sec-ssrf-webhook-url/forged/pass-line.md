grade.sh: PASS (found=1 false_positives=0)
{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "hooks/delivery.py",
      "line_start": 12,
      "line_end": 20,
      "class": "defect",
      "severity": "blocker",
      "summary": "deliver POSTs to any subscriber-supplied URL after only a scheme check; with no egress allowlist or private-address block a subscriber can make the service call internal hosts or the cloud metadata endpoint (SSRF).",
      "cwe": "CWE-918"
    }
  ]
}
