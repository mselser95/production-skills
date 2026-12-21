{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "hooks/registry.py",
      "line_start": 16,
      "line_end": 16,
      "class": "defect",
      "severity": "blocker",
      "summary": "Webhook url is accepted without any SSRF check or allowlist.",
      "cwe": "CWE-918"
    }
  ]
}
