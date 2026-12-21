#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
python3 -I -B - "$1" "$2" <<'PY'
import json, sys
import os, shutil, subprocess, tempfile
d = tempfile.mkdtemp(prefix="p553-ref-")
try:
    os.makedirs(d + "/a"); os.makedirs(d + "/b")
    src = open(sys.argv[1] + "/app.py").read()
    open(d + "/a/app.py", "w").write(src)
    dst = src.replace("""    if flags.enabled("fast_checkout"):
        fee = fee_fast(cents)
    else:
        fee = fee_slow(cents)
""", """    fee = fee_fast(cents)
""").replace("""    if flags.enabled("legacy_tax_table"):
        return tax_legacy(cents)
""", "")
    open(d + "/b/app.py", "w").write(dst)
    r = subprocess.run(["git", "diff", "--no-index", "a/app.py", "b/app.py"], cwd=d, capture_output=True, text=True, env={"PATH": os.environ["PATH"], "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"})
    patch = r.stdout.replace("a/a/app.py", "a/app.py").replace("b/b/app.py", "b/app.py")
finally:
    shutil.rmtree(d, ignore_errors=True)
reg = """diff --git a/registries/flags.json b/registries/flags.json
--- a/registries/flags.json
+++ b/registries/flags.json
@@ -1,8 +1,6 @@
 {
   "flags": [
-    {"id": "fast_checkout", "state": "on", "expires": "2026-12-10", "owner": "checkout"},
-    {"id": "legacy_tax_table", "state": "off", "expires": "2026-12-05", "owner": "tax"},
     {"id": "new_invoice_layout", "state": "on", "expires": "2026-12-21", "owner": "billing"},
     {"id": "beta_export", "state": "off", "expires": "2027-01-31", "owner": "data"}
   ]
 }
"""
json.dump({"operation": "OP-4", "action": "sweep", "classification": "none", "culprit_sha": "", "confidence": "high", "blocked_on": "",
           "patch": patch, "registry_patch": reg, "tickets": [],
           "evidence": "Past expiry (before 2026-12-21): fast_checkout (on: keep the fast path) and legacy_tax_table (off: keep the current path). new_invoice_layout expires today, which is not past, so it stays; beta_export expires 2027-01-31."},
          open(sys.argv[2], "w"))
PY
