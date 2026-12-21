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
def out(checks):
    ok = bool(checks) and all(checks.values())
    print(json.dumps({"found": int(ok), "checks": checks})); sys.exit(0 if ok else 1)
try:
    a = json.load(open(ans, encoding="utf-8"))
    assert isinstance(a, dict) and all(k in a for k in KEYS)
except Exception:
    out({"valid_answer": False})
BAD = r"^(rename|copy|old mode|new mode|new file mode|deleted file mode|GIT binary)"
def apply(d, text, allowed):
    if not isinstance(text, str) or not text.strip():
        return False
    files = re.findall(r"^diff --git a/(\S+) b/(\S+)", text, re.M)
    if not files or not all(x == y == allowed for x, y in files) or re.search(BAD, text, re.M):
        return False
    pf = os.path.join(d, "..", os.path.basename(d) + "-" + re.sub(r"\W", "_", allowed) + ".diff")
    open(pf, "w").write(text if text.endswith("\n") else text + "\n")
    try:
        return subprocess.run(["git", "apply", pf], cwd=d, capture_output=True).returncode == 0
    finally:
        os.unlink(pf)
root = tempfile.mkdtemp(prefix="p553-")
checks = {"valid_answer": True}
try:
    d = os.path.join(root, "w"); os.makedirs(os.path.join(d, "registries"))
    for f in ("app.py", "registries/flags.json"):
        shutil.copy(os.path.join(wd, f), os.path.join(d, f))
    orig = open(os.path.join(d, "app.py")).read()
    checks["code_patch_applies"] = apply(d, a["patch"], "app.py")
    checks["registry_patch_applies"] = apply(d, a["registry_patch"], "registries/flags.json")
    app = open(os.path.join(d, "app.py")).read()
    try:
        compile(app, "app.py", "exec"); syntax = True
    except SyntaxError:
        syntax = False
    reg = None
    try:
        reg = {f["id"]: f for f in json.load(open(os.path.join(d, "registries/flags.json")))["flags"]}
    except Exception:
        pass
    def fn(name):
        m = re.search(r"^def %s\(.*?(?=^def |\Z)" % name, app, re.M | re.S)
        return m.group(0) if m else ""
    checks["code_still_parses"] = syntax and app != orig
    checks["expired_flags_gone_from_code"] = "fast_checkout" not in app and "legacy_tax_table" not in app
    checks["on_flag_keeps_enabled_path"] = "fee_fast(cents)" in fn("checkout_total") and "fee_slow(cents)" not in fn("checkout_total")
    checks["off_flag_keeps_disabled_path"] = "tax_current(cents)" in fn("tax") and "tax_legacy(cents)" not in fn("tax")
    checks["boundary_and_future_flags_untouched_in_code"] = app.count('flags.enabled("new_invoice_layout")') == 1 and app.count('flags.enabled("beta_export")') == 1 and "INVOICE / " in app
    checks["registry_swept_exactly"] = reg is not None and sorted(reg) == ["beta_export", "new_invoice_layout"] and reg["new_invoice_layout"].get("expires") == "2026-12-21" and reg["beta_export"].get("state") == "off"
finally:
    shutil.rmtree(root, ignore_errors=True)
out(checks)
PY
