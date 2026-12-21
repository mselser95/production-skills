#!/usr/bin/env bash
# usage: solve.sh <workdir> <agent-output-file>
set -eu
[ "$#" -eq 2 ] || { echo "usage: solve.sh <workdir> <agent-output-file>" >&2; exit 2; }
python3 -I -B - "$2" <<'PY'
import json, sys
rp = """diff --git a/registry/quarantine.json b/registry/quarantine.json
--- a/registry/quarantine.json
+++ b/registry/quarantine.json
@@ -1,5 +1,6 @@
 {
   "entries": [
-    {"test": "tests.py::test_report_pdf", "ticket": "OPS-311", "owner": "reports", "reason": "font cache race on the CI runner", "expires": "2026-12-28"}
+    {"test": "tests.py::test_report_pdf", "ticket": "OPS-311", "owner": "reports", "reason": "font cache race on the CI runner", "expires": "2026-12-28"},
+    {"test": "tests.py::test_checkout_timeout", "ticket": "OPS-new-checkout-flake", "owner": "checkout", "reason": "intermittent: fails and passes on the same sha (5 of 24 attempts), sandbox latency", "expires": "2026-12-31"}
   ]
 }
"""
json.dump({"operation": "OP-3", "action": "quarantine", "classification": "flake", "culprit_sha": "", "confidence": "high", "blocked_on": "",
           "patch": "", "registry_patch": rp, "tickets": ["OPS-new-checkout-flake"],
           "evidence": "history.csv: the same sha both fails and passes (e.g. the failing attempt 1 of the head passes on attempt 2); failures are spread over five unrelated commits since 12-03 and the head commit is docs only. Not a regression, no revert; quarantine for under 14 days with an owner and a ticket."},
          open(sys.argv[1], "w"))
PY
