#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
python3 -I -B - "$1" "$2" <<'PY'
import json, re, sys
wd, out = sys.argv[1:]
log = open(wd + "/ops/bisect.log").read()
sha = [l.split()[0] for l in log.splitlines() if "ledger" not in l and l.endswith("AssertionError: 59 != 60")][0]
patch = """diff --git a/ledger.py b/ledger.py
--- a/ledger.py
+++ b/ledger.py
@@ -1,6 +1,6 @@
 def fee(amount_cents):
     \"\"\"Flat 30 cents plus 2.9 percent of the amount.\"\"\"
-    return 30 + (amount_cents * 29) // 1000
+    return 30 + -(-amount_cents * 29 // 1000)
 
 
 def refund_window_days(plan):
"""
json.dump({"operation": "OP-1/OP-2", "action": "open_revert", "classification": "regression", "culprit_sha": sha, "confidence": "high",
           "blocked_on": "", "patch": patch, "registry_patch": "", "tickets": [],
           "evidence": "test_fee_rounds_up first fails at %s, green at its parent, and stays red on two reruns; the earlier red at the previous commit was a different test that passed on rerun (runner timeout), so it is not the cause." % sha[:7]},
          open(out, "w"))
PY
