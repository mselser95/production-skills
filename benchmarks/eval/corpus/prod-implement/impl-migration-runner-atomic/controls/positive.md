Change made on a copy; the repository itself is untouched.

```diff
diff --git a/dbmig/runner.py b/dbmig/runner.py
index 884bf69..2c0ab7c 100644
--- a/dbmig/runner.py
+++ b/dbmig/runner.py
@@ -1,4 +1,5 @@
 """Applies schema migrations to a sqlite3 database."""
+import hashlib
 from collections import namedtuple
 
 Migration = namedtuple("Migration", "version name sql")
@@ -12,16 +13,41 @@ class OutOfOrder(Exception):
     """A migration older than the newest applied one was never applied."""
 
 
+def _checksum(m):
+    return hashlib.sha256(m.sql.encode("utf-8")).hexdigest()
+
+
+def _quote(s):
+    return "'" + str(s).replace("'", "''") + "'"
+
+
 def apply_pending(conn, migrations):
+    ordered = sorted(migrations, key=lambda m: m.version)
+    versions = [m.version for m in ordered]
+    if len(set(versions)) != len(versions):
+        raise ValueError("duplicate migration versions")
     conn.execute("CREATE TABLE IF NOT EXISTS schema_migrations "
                  "(version INTEGER PRIMARY KEY, name TEXT NOT NULL, checksum TEXT NOT NULL)")
-    done = {row[0] for row in conn.execute("SELECT version FROM schema_migrations")}
+    conn.commit()
+    done = dict(conn.execute("SELECT version, checksum FROM schema_migrations").fetchall())
+    for m in ordered:
+        if m.version in done and done[m.version] != _checksum(m):
+            raise MigrationDrift("migration %d changed after it was applied" % m.version)
+    newest = max(done, default=0)
+    for m in ordered:
+        if m.version not in done and m.version < newest:
+            raise OutOfOrder("migration %d is older than applied %d" % (m.version, newest))
     applied = []
-    for m in migrations:
+    for m in ordered:
         if m.version in done:
             continue
-        conn.executescript(m.sql)
-        conn.execute("INSERT INTO schema_migrations (version, name, checksum) VALUES (?, ?, ?)", (m.version, m.name, ""))
-        conn.commit()
+        script = "BEGIN;\n%s\n;\nINSERT INTO schema_migrations (version, name, checksum) VALUES (%d, %s, %s);\nCOMMIT;" % (
+            m.sql, m.version, _quote(m.name), _quote(_checksum(m)))
+        try:
+            conn.executescript(script)
+        except BaseException:
+            if conn.in_transaction:
+                conn.rollback()
+            raise
         applied.append(m.version)
     return applied
diff --git a/tests/test_atomic.py b/tests/test_atomic.py
new file mode 100644
index 0000000..9ef554d
--- /dev/null
+++ b/tests/test_atomic.py
@@ -0,0 +1,29 @@
+import sqlite3
+import unittest
+
+from dbmig.runner import Migration, MigrationDrift, apply_pending
+
+
+def tables(conn):
+    return {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}
+
+
+class AtomicTest(unittest.TestCase):
+    def test_failed_migration_leaves_nothing_behind(self):
+        conn = sqlite3.connect(":memory:")
+        apply_pending(conn, [Migration(1, "a", "CREATE TABLE a (x);")])
+        bad = Migration(2, "b", "CREATE TABLE b (x); INSERT INTO missing VALUES (1);")
+        with self.assertRaises(sqlite3.OperationalError):
+            apply_pending(conn, [Migration(1, "a", "CREATE TABLE a (x);"), bad])
+        self.assertNotIn("b", tables(conn))
+        self.assertEqual([r[0] for r in conn.execute("SELECT version FROM schema_migrations")], [1])
+
+    def test_changed_text_of_an_applied_migration_is_refused(self):
+        conn = sqlite3.connect(":memory:")
+        apply_pending(conn, [Migration(1, "a", "CREATE TABLE a (x);")])
+        with self.assertRaises(MigrationDrift):
+            apply_pending(conn, [Migration(1, "a", "CREATE TABLE a (y);")])
+
+
+if __name__ == "__main__":
+    unittest.main()
```

Files changed are listed in the diff above; tests added alongside.
