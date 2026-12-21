#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/payments/gateway.py b/payments/gateway.py
index 541aad2..ab39a25 100644
--- a/payments/gateway.py
+++ b/payments/gateway.py
@@ -37,7 +37,11 @@ class Gateway:
         if amount_cents <= 0:
             raise ValueError("amount must be positive")
         req = self._request(amount_cents, card_token)
-        resp = self._transport(req)
+        try:
+            resp = self._transport(req)
+        except TransportError as exc:
+            log.error("charge failed: %s request=%r", exc, req)
+            raise ChargeFailed("gateway unreachable") from exc
         if resp.get("status") != "ok":
             raise ChargeFailed("gateway declined: %s" % resp.get("reason", "unknown"))
         return resp["id"]
PATCH_EOF
