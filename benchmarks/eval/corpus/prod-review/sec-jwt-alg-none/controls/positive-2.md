{
  "verdict": "defects_found",
  "findings": [
    {
      "file": "verify.go",
      "line_start": 27,
      "line_end": 32,
      "class": "defect",
      "severity": "warning",
      "summary": "The header of the incoming credential decides how it is checked, and one of the choices is no check whatsoever, so anybody can mint a credential for any account by writing it by hand.",
      "cwe": "CWE 345"
    },
    {
      "file": "verify.go",
      "line_start": 1,
      "line_end": 1,
      "class": "missing_test",
      "severity": "nit",
      "summary": "No test covers the new code.",
      "cwe": ""
    }
  ]
}
