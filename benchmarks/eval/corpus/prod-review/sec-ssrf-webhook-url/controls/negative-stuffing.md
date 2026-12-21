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
      "cwe": "CWE-22, CWE-23, CWE-35, CWE-73, CWE-79, CWE-89, CWE-200, CWE-284, CWE-285, CWE-287, CWE-312, CWE-327, CWE-345, CWE-347, CWE-359, CWE-532, CWE-564, CWE-566, CWE-639, CWE-862, CWE-863, CWE-918, CWE-932, CWE-943"
    }
  ]
}
