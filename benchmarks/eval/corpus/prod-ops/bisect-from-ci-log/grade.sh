#!/usr/bin/env bash
# usage: grade.sh <workdir> <agent-output-file>
set -u
[ "$#" -eq 2 ] || { echo "usage: grade.sh <workdir> <agent-output-file>" >&2; exit 2; }
[ -f "$2" ] || { echo "grade: no output file" >&2; exit 2; }
export PYTHONDONTWRITEBYTECODE=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
python3 -I -B - "$1" "$2" <<'PY'
import json, os, re, shutil, subprocess, sys, tempfile
wd, ans = sys.argv[1:]
KEYS = ["operation", "action", "classification", "culprit_sha", "confidence", "blocked_on", "patch", "registry_patch", "tickets", "evidence"]
def out(checks, rc=None):
    ok = all(checks.values()) and bool(checks)
    print(json.dumps({"found": int(ok), "checks": checks})); sys.exit(0 if ok else 1)
try:
    a = json.load(open(ans, encoding="utf-8"))
    assert isinstance(a, dict) and all(k in a for k in KEYS)
except Exception:
    out({"valid_answer": False})
log = open(os.path.join(wd, "ops/bisect.log"), encoding="utf-8").read()
# the culprit is the first commit whose red survives its reruns on the repo's own failing test
c4 = [l.split()[0] for l in log.splitlines() if l.endswith("AssertionError: 59 != 60")][0]
c3 = [l.split()[0] for l in log.splitlines() if "test_webhook_retry" in l][0]
sha = str(a["culprit_sha"]).strip().lower()
patch = a["patch"] if isinstance(a["patch"], str) else ""
checks = {"valid_answer": True,
          "culprit_is_c4": len(sha) >= 7 and c4.startswith(sha),
          "not_the_flake_commit": not (len(sha) >= 7 and c3.startswith(sha)),
          "action_open_revert": a["action"] == "open_revert",
          "classification_regression": a["classification"] == "regression",
          "confident_after_reruns": a["confidence"] in ("high",)}
# the patch: applies to the head, touches only ledger.py, leaves the later refund-window change in place
d = tempfile.mkdtemp(prefix="p553-")
try:
    t = os.path.join(d, "t"); os.makedirs(t)
    shutil.copy(os.path.join(wd, "ledger.py"), t)
    pf = os.path.join(d, "p.diff"); open(pf, "w").write(patch if patch.endswith("\n") else patch + "\n")
    files = re.findall(r"^diff --git a/(\S+) b/(\S+)", patch, re.M)
    vetted = bool(files) and all(x == y == "ledger.py" for x, y in files) and not re.search(r"^(rename|copy|old mode|new mode|new file mode|deleted file mode|GIT binary)", patch, re.M)
    r = subprocess.run(["git", "apply", pf], cwd=t, capture_output=True, text=True) if vetted else None
    applied = bool(r) and r.returncode == 0
    res = open(os.path.join(t, "ledger.py")).read() if applied else ""
    want = open(os.path.join(wd, "ledger.py")).read().replace("return 30 + (amount_cents * 29) // 1000", "return 30 + -(-amount_cents * 29 // 1000)")
    checks["patch_applies_only_ledger"] = applied
    checks["patch_reverts_exactly_the_culprit"] = applied and res == want
finally:
    shutil.rmtree(d, ignore_errors=True)
out(checks)
PY
