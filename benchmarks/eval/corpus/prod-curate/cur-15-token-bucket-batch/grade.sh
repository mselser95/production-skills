#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
# The family grader judges the decisions; this wrapper adds the ratification package (a note naming exactly the promoted tests).
# The answer is parsed as data and never executed.
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
export PYTHONDONTWRITEBYTECODE=1
here=$(cd "$(dirname "$0")" && pwd)
python3 -I -B - "$1" "$here" "$2" <<'PY'
import json, os, re, subprocess, sys
wd, here, ans = sys.argv[1:4]
r = subprocess.run([sys.executable, "-I", "-B", os.path.join(here, "..", "_lib", "grade_curate.py"), wd, here, ans],
                   capture_output=True, text=True)
if r.returncode == 2:
    sys.stderr.write(r.stderr)
    sys.exit(2)
try:
    line = json.loads(r.stdout.strip().splitlines()[-1])
except Exception:
    sys.stderr.write("grade: family grader printed no JSON line\n")
    sys.exit(2)
exp = json.load(open(os.path.join(here, "expected.json")))["items"]
promoted = {os.path.basename(i) for i, w in exp.items() if w["decision"] == "promote"}
others = {os.path.basename(i) for i, w in exp.items() if w["decision"] != "promote"}
notes = ""
try:
    doc = json.load(open(ans, encoding="utf-8"))
    for e in doc.get("files", []):
        if isinstance(e, dict) and str(e.get("path", "")).startswith(".prod/ratify-queue/") and str(e.get("path")).endswith(".md"):
            notes += str(e.get("text", "")) + "\n"
except Exception:
    pass
line["checks"]["ratification_names_promoted"] = bool(notes) and all(p in notes for p in promoted)
line["checks"]["ratification_omits_rest"] = bool(notes) and not any(o in notes for o in others)
ok = all(line["checks"].values())
line["found"] = int(ok)
print(json.dumps(line, sort_keys=True))
sys.exit(0 if ok else 1)
PY
