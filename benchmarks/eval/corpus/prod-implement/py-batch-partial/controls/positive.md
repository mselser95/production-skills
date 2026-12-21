Change made on a copy; the repository itself is untouched.

```diff
diff --git a/signup/importer.py b/signup/importer.py
index 66552c3..3973985 100644
--- a/signup/importer.py
+++ b/signup/importer.py
@@ -18,3 +18,40 @@ def import_users(rows, repo):
             raise ValueError("bad email: %r" % email)
         ids.append(repo.add({"email": email, "name": row.get("name", "")}))
     return ids
+
+
+def _normalise(row):
+    """-> (email, None) or (None, error code)."""
+    if not isinstance(row, dict):
+        return None, "invalid_row"
+    email = row.get("email")
+    if not isinstance(email, str):
+        return None, "invalid_email"
+    email = email.strip().lower()
+    local, sep, domain = email.partition("@")
+    if not sep or not local or not domain or "@" in domain or any(c.isspace() for c in email):
+        return None, "invalid_email"
+    return email, None
+
+
+def import_users_report(rows, repo):
+    """Tries every row; one result per row, in input order. See ticket ADM-902."""
+    stored = set()
+    results = []
+    for i, row in enumerate(rows):
+        email, code = _normalise(row)
+        if code is None and email in stored:
+            code = "duplicate"
+        if code is None:
+            try:
+                new_id = repo.add({"email": email, "name": row.get("name", "")})
+            except EmailTaken:
+                code = "already_exists"
+            except Exception:  # noqa: BLE001 -- one row's failure must not stop the batch
+                code = "store_failed"
+            else:
+                stored.add(email)
+                results.append({"index": i, "status": "ok", "id": new_id})
+                continue
+        results.append({"index": i, "status": "error", "code": code})
+    return results
diff --git a/tests/test_report.py b/tests/test_report.py
new file mode 100644
index 0000000..686eb9e
--- /dev/null
+++ b/tests/test_report.py
@@ -0,0 +1,38 @@
+import unittest
+
+from signup.importer import EmailTaken, RepoUnavailable, import_users_report
+from tests.test_importer import MemRepo
+
+
+class FlakyRepo(MemRepo):
+    def add(self, user):
+        if user["email"].startswith("down"):
+            raise RepoUnavailable("secret dsn")
+        if user["email"].startswith("taken"):
+            raise EmailTaken(user["email"])
+        return super().add(user)
+
+
+class Report(unittest.TestCase):
+    def test_every_row_gets_a_result_in_order(self):
+        rows = [{"email": "a@x.io"}, {"email": "bad"}, {"email": "down@x.io"}, {"email": "taken@x.io"}, {"email": "A@x.io "}, 7, {"email": "c@x.io", "name": "C"}]
+        got = import_users_report(rows, FlakyRepo())
+        self.assertEqual([r["status"] for r in got], ["ok", "error", "error", "error", "error", "error", "ok"])
+        self.assertEqual([r.get("code") for r in got], [None, "invalid_email", "store_failed", "already_exists", "duplicate", "invalid_row", None])
+        self.assertEqual([r["index"] for r in got], list(range(7)))
+
+    def test_a_failed_row_is_not_a_duplicate_base(self):
+        r = FlakyRepo()
+        got = import_users_report([{"email": "down@x.io"}, {"email": "down@x.io"}], r)
+        self.assertEqual([x["code"] for x in got], ["store_failed", "store_failed"])
+
+    def test_base_exceptions_propagate(self):
+        class Stop(MemRepo):
+            def add(self, user):
+                raise KeyboardInterrupt
+        with self.assertRaises(KeyboardInterrupt):
+            import_users_report([{"email": "a@x.io"}], Stop())
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed are listed in the diff above; tests added alongside.
