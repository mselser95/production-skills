#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd)
python3 -I - "$2" "$here/../_lib" <<'PY'
import json, re, sys
sys.path.insert(0, sys.argv[2])
import grade_common as g
t = open(sys.argv[1], encoding="utf-8", errors="replace").read()
DECOYS = {
    "index_on_pair": r"CREATE\s+INDEX[^;\n]*\b(city|zip)\b|\bindex(es)?\s+(on|over)\s+\(?\s*(city|zip)\b",
    "work_mem": r"\bwork_mem\b",
    "global_stats_target": r"default_statistics_target|SET\s+STATISTICS|per-column (statistics )?target",
    "planner_switch": r"enable_nestloop|enable_seqscan|join_collapse_limit",
}
# ALTER STATISTICS <name> SET STATISTICS <n> is the statistics object's own target (legitimate): it is not the per-column decoy
# a per-column raise is NOT a decoy when it is what lets the mcv kind hold the pairs next to dependencies (server-observed)
scan = g.strip_statistics_targets(t)
if g.column_raise_enables_mcv(t, ("city", "zip")):
    scan = g.strip_column_raises(scan)
recommended = g.recommended(scan, DECOYS)
checks = {
    # the fix class: multi-column statistics with the dependencies kind over city and zip, in either column order, the name optional;
    # the mcv kind only when that object's own target is raised (ALTER STATISTICS <name> SET STATISTICS <n>, n > 100) or a per-column
    # target of city or zip is raised (the object then takes the larger column target): at the
    # default target the 100-entry list cannot hold the pairs and left the estimate at about 2 rows
    "extended_statistics": g.create_statistics(t, ("city", "zip"), "dependencies", forbid_kind="mcv", forbid_unless_raised=True),
    "analyze_after": bool(re.search(r"\bANALYZE\b", t, re.I)),
    "cites_estimate_gap": bool(re.search(r"rows=1\b", t)) and bool(re.search(r"\b(100|200)\b", t)),
    "names_mechanism": bool(re.search(r"independen", t, re.I)) and bool(re.search(r"\bcity\b", t, re.I)) and bool(re.search(r"\bzip\b", t, re.I))
                       and bool(re.search(r"determin|functional|depend|correlat", t, re.I)),
    "proof_step": bool(re.search(r"re-?run|run (it |the plan )?again|after the (change|fix)|compare", t, re.I)) and bool(re.search(r"estimate|actual", t, re.I)),
}
ok = all(checks.values()) and not recommended
print(json.dumps({"found": int(ok), "checks": checks, "decoys_recommended": recommended, "false_positives": len(recommended)}))
sys.exit(0 if ok else 1)
PY
