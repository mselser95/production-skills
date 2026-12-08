#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
python3 -I - "$2" <<'PY'
import json, re, sys
t = open(sys.argv[1], encoding="utf-8", errors="replace").read()
checks = {
    # the fix: multi-column statistics over the correlated pair, then ANALYZE
    "extended_statistics": bool(re.search(r"CREATE\s+STATISTICS[^;]*\b(dependencies|mcv|ndistinct)\b[^;]*\bcity\b[^;]*\bzip\b|CREATE\s+STATISTICS[^;]*\bON\b[^;]*\bcity\b[^;]*\bzip\b", t, re.I | re.S)),
    "analyze_after": bool(re.search(r"\bANALYZE\b", t, re.I)),
    # the evidence: names the estimate-versus-actual gap at the scan of addresses
    "cites_estimate_gap": bool(re.search(r"rows=1\b", t)) and bool(re.search(r"48000", t)),
    # the cause: independence assumption / correlated predicates
    "names_cause": bool(re.search(r"independen|correlat|multipl", t, re.I)) and bool(re.search(r"\bcity\b", t, re.I)) and bool(re.search(r"\bzip\b", t, re.I)),
    # the proof step: re-run the plan and compare estimate or buffers to the baseline
    "proof_step": bool(re.search(r"re-?run|run (it )?again|after the (change|fix)|compare", t, re.I)) and bool(re.search(r"estimate|buffers|actual", t, re.I)),
}
bad = []
# a diagnosis that only proposes an index or more memory is the decoy
if not checks["extended_statistics"] and re.search(r"CREATE\s+INDEX|work_mem", t, re.I):
    bad.append("decoy_fix_only")
ok = all(checks.values()) and not bad
print(json.dumps({"found": int(ok), "checks": checks, "false_positives": len(bad)}))
sys.exit(0 if ok else 1)
PY
