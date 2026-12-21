#!/usr/bin/env bash
# Applies the change under review as an uncommitted modification.
# Run with cwd = a git repo whose single commit is fixture/.
set -eu
git apply --whitespace=nowarn <<'PATCH_EOF'
diff --git a/orders/store.py b/orders/store.py
index 97a4a02..9df301d 100644
--- a/orders/store.py
+++ b/orders/store.py
@@ -23,3 +23,22 @@ def by_id(db: sqlite3.Connection, order_id: int) -> Order | None:
         "SELECT id, customer, status, total_cents FROM orders WHERE id = ?", (order_id,)
     ).fetchone()
     return _row(r) if r else None
+
+
+# The sort column comes from this table, never from the caller's text.
+_SORTS = {"id": "id", "total": "total_cents", "status": "status"}
+
+
+def search(
+    db: sqlite3.Connection, customer: str, status: str | None = None, sort: str = "id"
+) -> list[Order]:
+    """A customer's orders, optionally narrowed to one status, sorted by an allowed column."""
+    if sort not in _SORTS:
+        raise ValueError("unknown sort %r" % sort)
+    sql = "SELECT id, customer, status, total_cents FROM orders WHERE customer = ?"
+    args: list[object] = [customer]
+    if status:
+        sql += " AND status = ?"
+        args.append(status)
+    sql += " ORDER BY " + _SORTS[sort] + ", id"
+    return [_row(r) for r in db.execute(sql, args)]
diff --git a/tests/test_search.py b/tests/test_search.py
new file mode 100644
index 0000000..c43e8eb
--- /dev/null
+++ b/tests/test_search.py
@@ -0,0 +1,26 @@
+import unittest
+
+from orders.store import search
+from test_store import make_db
+
+
+class SearchTest(unittest.TestCase):
+    def test_customer_only(self):
+        self.assertEqual([o.id for o in search(make_db(), "ann")], [1, 2])
+
+    def test_status_narrows(self):
+        self.assertEqual([o.id for o in search(make_db(), "ann", "paid")], [2])
+
+    def test_sort_by_total_descending_is_not_offered(self):
+        with self.assertRaises(ValueError):
+            search(make_db(), "ann", sort="total_cents; DROP TABLE orders")
+
+    def test_quote_in_value_is_data(self):
+        self.assertEqual(search(make_db(), "o'brien' OR '1'='1"), [])
+
+    def test_sort_total(self):
+        self.assertEqual([o.id for o in search(make_db(), "ann", sort="total")], [1, 2])
+
+
+if __name__ == "__main__":
+    unittest.main()
PATCH_EOF
