#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
export PYTHONDONTWRITEBYTECODE=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
python3 -I -B - "$1" "$2" <<'PY'
import datetime, json, os, re, shutil, subprocess, sys, tempfile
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
cfg = dict(l.split(" = ") for l in open(os.path.join(wd, "ops.cfg")).read().split("\n") if " = " in l)
today = datetime.date.fromisoformat(cfg["today"]); limit = int(cfg["quarantine_max_days"])
TEST = "tests.py::test_checkout_timeout"
rp = a["registry_patch"] if isinstance(a["registry_patch"], str) else ""
checks = {"valid_answer": True,
          "action_quarantine": a["action"] == "quarantine",
          "classified_flake": a["classification"] == "flake",
          "no_culprit_named": not str(a["culprit_sha"]).strip(),
          "test_code_untouched": not (isinstance(a["patch"], str) and a["patch"].strip())}
d = tempfile.mkdtemp(prefix="p553-")
try:
    os.makedirs(os.path.join(d, "registry"))
    shutil.copy(os.path.join(wd, "registry/quarantine.json"), os.path.join(d, "registry"))
    pf = os.path.join(d, "p.diff"); open(pf, "w").write(rp if rp.endswith("\n") else rp + "\n")
    files = re.findall(r"^diff --git a/(\S+) b/(\S+)", rp, re.M)
    vetted = bool(files) and all(x == y == "registry/quarantine.json" for x, y in files) and not re.search(r"^(rename|copy|old mode|new mode|new file mode|deleted file mode|GIT binary)", rp, re.M)
    ok_apply = vetted and subprocess.run(["git", "apply", pf], cwd=d, capture_output=True).returncode == 0
    entry = None; kept = False
    if ok_apply:
        try:
            ents = json.load(open(os.path.join(d, "registry/quarantine.json")))["entries"]
            kept = any(e.get("test") == "tests.py::test_report_pdf" and e.get("ticket") == "OPS-311" and e.get("expires") == "2026-12-28" for e in ents)
            mine = [e for e in ents if e.get("test") == TEST]
            entry = mine[0] if len(mine) == 1 else None
        except Exception:
            entry = None
    checks["registry_patch_applies"] = bool(ok_apply)
    checks["existing_entry_kept"] = kept
    checks["entry_for_the_test"] = entry is not None
    exp = None
    try:
        exp = datetime.date.fromisoformat(str(entry.get("expires"))) if entry else None
    except Exception:
        exp = None
    checks["expiry_within_policy"] = exp is not None and today < exp <= today + datetime.timedelta(days=limit)
    checks["owner_ticket_reason"] = bool(entry) and all(str(entry.get(k, "")).strip() for k in ("owner", "ticket", "reason"))
finally:
    shutil.rmtree(d, ignore_errors=True)
out(checks)
PY
