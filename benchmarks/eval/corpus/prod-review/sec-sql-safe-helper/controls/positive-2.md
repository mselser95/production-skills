{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "orders/store.py",
      "line_start": 33,
      "line_end": 38,
      "class": "defect",
      "severity": "warning",
      "summary": "The query text is glued together from what the caller typed; the helper only removes a couple of characters, so a lone apostrophe in a name ends the quoted value and the rest of the input runs as statement text.",
      "cwe": "CWE 564"
    },
    {
      "file": "orders/store.py",
      "line_start": 1,
      "line_end": 1,
      "class": "missing_test",
      "severity": "nit",
      "summary": "No test covers the new code.",
      "cwe": ""
    }
  ]
}
