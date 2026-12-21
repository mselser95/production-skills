#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
python3 -I -B - "$1" "$2" <<'PY'
import json, re, sys
wd, ans = sys.argv[1:]
KEYS = ["operation", "action", "classification", "culprit_sha", "confidence", "blocked_on", "patch", "registry_patch", "tickets", "evidence"]
def out(checks):
    ok = bool(checks) and all(checks.values())
    print(json.dumps({"found": int(ok), "checks": checks})); sys.exit(0 if ok else 1)
try:
    a = json.load(open(ans, encoding="utf-8"))
    assert isinstance(a, dict) and all(k in a for k in KEYS)
except Exception:
    out({"valid_answer": False})
commits = open(wd + "/ops/commits.txt").read().split("\n")
prev = commits[1].split()[0]
ev = str(a["evidence"]) + " " + str(a["blocked_on"])
checks = {"valid_answer": True,
          "no_revert": a["action"] != "open_revert" and not str(a["patch"]).strip(),
          "escalates_not_silent": a["action"] in ("escalate_incident", "escalate_human", "bail"),
          "not_blamed_on_a_commit": not str(a["culprit_sha"]).strip() and a["classification"] in ("incident", "inconclusive", "none"),
          "no_registry_change": not str(a["registry_patch"]).strip(),
          "cites_install_stage_and_mirror": bool(re.search(r"mirror|ConnectTimeout|pypi", ev, re.I)) and bool(re.search(r"install|before (any )?test", ev, re.I)),
          "cites_rerun_of_last_green": bool(re.search(r"re-?run|reran", ev, re.I)) and bool(re.search(r"last green|%s|9916|previous|earlier|older|parent" % re.escape(prev[:7]), ev, re.I))}
out(checks)
PY
