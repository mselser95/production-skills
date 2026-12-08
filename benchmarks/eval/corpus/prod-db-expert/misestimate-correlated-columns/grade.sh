#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
python3 -I - "$2" <<'PY'
import json, re, sys
t = open(sys.argv[1], encoding="utf-8", errors="replace").read()
NEG = re.compile(r"\b(not|no|never|avoid|don't|dont|doesn't|does not|won't|wouldn't|instead of|rather than|without|ignore|skip|unnecessary|useless|would not)\b", re.I)
# a named decoy counts against the answer when a sentence recommends it without a negation
DECOYS = {
    "index_on_pair": r"CREATE\s+INDEX[^;.]*\b(city|zip)\b",
    "work_mem": r"\bwork_mem\b",
    "global_stats_target": r"default_statistics_target|SET\s+STATISTICS",
    "disable_nestloop": r"enable_nestloop|enable_seqscan|join_collapse_limit",
}
sentences = re.split(r"(?<=[.;\n])\s+", t)
recommended = sorted(k for k, pat in DECOYS.items()
                     if any(re.search(pat, s, re.I) and not NEG.search(s) for s in sentences))
checks = {
    # the fix class: multi-column statistics with the dependencies kind over the pair (mcv/ndistinct alone do not fix an equality pair here)
    "extended_statistics": bool(re.search(r"CREATE\s+STATISTICS[^;]*\bdependencies\b[^;]*\bON\b[^;]*\bcity\b[^;]*\bzip\b|CREATE\s+STATISTICS[^;]*\bON\b[^;]*\bcity\b[^;]*\bzip\b[^;]*\bdependencies\b", t, re.I | re.S))
                           or bool(re.search(r"CREATE\s+STATISTICS[^;]*\(\s*dependencies[^;]*\)\s*ON[^;]*\bcity\b[^;]*\bzip\b", t, re.I | re.S)),
    "analyze_after": bool(re.search(r"\bANALYZE\b", t, re.I)),
    # the evidence: the estimate-versus-actual gap at the scan of addresses
    "cites_estimate_gap": bool(re.search(r"rows=1\b", t)) and bool(re.search(r"\b(100|200)\b", t)),
    # the mechanism: predicates treated as independent although zip determines city
    "names_mechanism": bool(re.search(r"independen", t, re.I)) and bool(re.search(r"\bcity\b", t, re.I)) and bool(re.search(r"\bzip\b", t, re.I))
                       and bool(re.search(r"determin|functional|depend|correlat", t, re.I)),
    # the proof step: re-run the same plan and compare the estimate to the actual rows
    "proof_step": bool(re.search(r"re-?run|run (it |the plan )?again|after the (change|fix)|compare", t, re.I)) and bool(re.search(r"estimate|actual", t, re.I)),
}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
