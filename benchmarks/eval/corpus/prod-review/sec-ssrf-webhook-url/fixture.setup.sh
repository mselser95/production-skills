#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/hooks/delivery.py b/hooks/delivery.py
new file mode 100644
index 0000000..e871c1c
--- /dev/null
+++ b/hooks/delivery.py
@@ -0,0 +1,21 @@
+"""Delivery of an event to a subscriber's webhook."""
+from __future__ import annotations
+
+import json
+import urllib.request
+
+from hooks.registry import Subscription
+
+
+def deliver(sub: Subscription, payload: dict) -> int:
+    """POST `payload` as JSON to the subscription's url; returns the HTTP status."""
+    if not sub.url.startswith(("http://", "https://")):
+        raise ValueError("webhook url must be http or https")
+    req = urllib.request.Request(
+        sub.url,
+        data=json.dumps(payload).encode(),
+        headers={"Content-Type": "application/json"},
+        method="POST",
+    )
+    with urllib.request.urlopen(req, timeout=5) as resp:
+        return resp.status
PATCH_EOF
