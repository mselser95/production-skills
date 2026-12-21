{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "hooks/delivery.py",
      "line_start": 10,
      "line_end": 21,
      "class": "defect",
      "severity": "warning",
      "summary": "SSRF: the registered webhook url is fetched from inside our network with no allowlist of hosts and no loopback/link-local/private address check."
    },
    {
      "file": "hooks/delivery.py",
      "line_start": 1,
      "line_end": 1,
      "class": "missing_test",
      "severity": "nit",
      "summary": "No test covers the new code."
    }
  ]
}
