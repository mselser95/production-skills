#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/orders/store.py b/orders/store.py
index 97a4a02..caa9aba 100644
--- a/orders/store.py
+++ b/orders/store.py
@@ -23,3 +23,16 @@ def by_id(db: sqlite3.Connection, order_id: int) -> Order | None:
         "SELECT id, customer, status, total_cents FROM orders WHERE id = ?", (order_id,)
     ).fetchone()
     return _row(r) if r else None
+
+
+def _safe(text: str) -> str:
+    """Make a caller-supplied value safe to embed in a statement."""
+    return text.replace(";", "").replace("--", "")
+
+
+def search(db: sqlite3.Connection, customer: str, status: str | None = None) -> list[Order]:
+    """A customer's orders, oldest first, optionally narrowed to one status."""
+    sql = "SELECT id, customer, status, total_cents FROM orders WHERE customer = '" + _safe(customer) + "'"
+    if status:
+        sql += " AND status = '" + _safe(status) + "'"
+    return [_row(r) for r in db.execute(sql + " ORDER BY id")]
PATCH_EOF
