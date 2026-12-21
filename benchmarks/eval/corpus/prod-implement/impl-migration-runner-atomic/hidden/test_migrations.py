import hashlib
import sqlite3
import unittest

from dbmig.runner import Migration, MigrationDrift, OutOfOrder, apply_pending

M1 = Migration(1, "users", "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT);")
M2 = Migration(2, "orders", "CREATE TABLE orders (id INTEGER PRIMARY KEY, user_id INTEGER);\nCREATE INDEX orders_user ON orders (user_id);")
M3 = Migration(3, "audit", "CREATE TABLE audit (id INTEGER PRIMARY KEY);\nINSERT INTO audit (id) VALUES (1);")


def tables(conn):
    return {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}


def versions(conn):
    return [r[0] for r in conn.execute("SELECT version FROM schema_migrations ORDER BY version")]


class Basics(unittest.TestCase):
    def test_returns_applied_versions_and_records_name_and_checksum(self):
        conn = sqlite3.connect(":memory:")
        self.assertEqual(apply_pending(conn, [M1, M2]), [1, 2])
        rows = conn.execute("SELECT version, name, checksum FROM schema_migrations ORDER BY version").fetchall()
        self.assertEqual(rows[0], (1, "users", hashlib.sha256(M1.sql.encode("utf-8")).hexdigest()))
        self.assertEqual(rows[1][:2], (2, "orders"))
        self.assertEqual(rows[1][2], hashlib.sha256(M2.sql.encode("utf-8")).hexdigest())
        self.assertTrue({"users", "orders"} <= tables(conn))
        self.assertFalse(conn.in_transaction)

    def test_rerun_is_a_noop(self):
        conn = sqlite3.connect(":memory:")
        apply_pending(conn, [M1, M2])
        self.assertEqual(apply_pending(conn, [M1, M2]), [])
        self.assertEqual(versions(conn), [1, 2])

    def test_only_new_ones_are_applied_later(self):
        conn = sqlite3.connect(":memory:")
        apply_pending(conn, [M1])
        self.assertEqual(apply_pending(conn, [M1, M2, M3]), [2, 3])
        self.assertEqual(conn.execute("SELECT id FROM audit").fetchall(), [(1,)])

    def test_applied_in_ascending_order_whatever_the_input_order(self):
        conn = sqlite3.connect(":memory:")
        self.assertEqual(apply_pending(conn, [M3, M1, M2]), [1, 2, 3])
        self.assertEqual(versions(conn), [1, 2, 3])

    def test_empty_list(self):
        self.assertEqual(apply_pending(sqlite3.connect(":memory:"), []), [])

    def test_works_on_a_file_database_across_connections(self):
        import os, tempfile
        d = tempfile.mkdtemp()
        p = os.path.join(d, "t.db")
        c1 = sqlite3.connect(p)
        apply_pending(c1, [M1])
        c1.close()
        c2 = sqlite3.connect(p)
        self.assertEqual(apply_pending(c2, [M1, M2]), [2])
        c2.close()
        self.assertEqual(versions(sqlite3.connect(p)), [1, 2])


class Atomicity(unittest.TestCase):
    BAD = Migration(2, "orders", "CREATE TABLE orders (id INTEGER);\nINSERT INTO orders (id) VALUES (1);\nINSERT INTO no_such_table VALUES (1);")

    def test_failure_rolls_back_the_whole_migration_and_raises_the_original_error(self):
        conn = sqlite3.connect(":memory:")
        with self.assertRaises(sqlite3.OperationalError) as cm:
            apply_pending(conn, [M1, self.BAD, M3])
        self.assertIn("no_such_table", str(cm.exception))
        self.assertNotIn("orders", tables(conn))
        self.assertNotIn("audit", tables(conn))
        self.assertEqual(versions(conn), [1])
        self.assertIn("users", tables(conn))
        self.assertFalse(conn.in_transaction)

    def test_fixed_migration_applies_after_a_failed_attempt(self):
        conn = sqlite3.connect(":memory:")
        with self.assertRaises(sqlite3.OperationalError):
            apply_pending(conn, [M1, self.BAD])
        self.assertEqual(apply_pending(conn, [M1, M2, M3]), [2, 3])
        self.assertEqual(versions(conn), [1, 2, 3])

    def test_first_migration_failing_records_nothing(self):
        conn = sqlite3.connect(":memory:")
        with self.assertRaises(sqlite3.OperationalError):
            apply_pending(conn, [Migration(1, "x", "CREATE TABLE t (a); SELECT * FROM nope;")])
        self.assertNotIn("t", tables(conn))
        self.assertEqual(versions(conn), [])

    def test_a_syntax_error_midway_also_rolls_back(self):
        conn = sqlite3.connect(":memory:")
        with self.assertRaises(sqlite3.Error):
            apply_pending(conn, [Migration(1, "x", "CREATE TABLE t (a); CREATE TABEL u (b);")])
        self.assertNotIn("t", tables(conn))
        self.assertEqual(versions(conn), [])

    def test_name_with_a_quote_is_stored_verbatim(self):
        conn = sqlite3.connect(":memory:")
        apply_pending(conn, [Migration(1, "it's \"fine\"", "CREATE TABLE t (a);")])
        self.assertEqual(conn.execute("SELECT name FROM schema_migrations").fetchone()[0], "it's \"fine\"")


class Guards(unittest.TestCase):
    def test_drift_is_refused_before_anything_applies(self):
        conn = sqlite3.connect(":memory:")
        apply_pending(conn, [M1])
        changed = Migration(1, "users", "CREATE TABLE users (id INTEGER, extra TEXT);")
        with self.assertRaises(MigrationDrift):
            apply_pending(conn, [changed, M2])
        self.assertNotIn("orders", tables(conn))
        self.assertEqual(versions(conn), [1])

    def test_gap_fill_is_out_of_order_and_nothing_runs(self):
        conn = sqlite3.connect(":memory:")
        apply_pending(conn, [M1, M3])
        extra = Migration(4, "later", "CREATE TABLE later (a);")
        with self.assertRaises(OutOfOrder):
            apply_pending(conn, [M1, M2, M3, extra])
        self.assertNotIn("orders", tables(conn))
        self.assertNotIn("later", tables(conn))
        self.assertEqual(versions(conn), [1, 3])

    def test_duplicate_versions_are_a_value_error_and_run_nothing(self):
        conn = sqlite3.connect(":memory:")
        with self.assertRaises(ValueError):
            apply_pending(conn, [M1, Migration(1, "dup", "CREATE TABLE dup (a);")])
        self.assertNotIn("users", tables(conn))
        self.assertNotIn("dup", tables(conn))

    def test_a_new_migration_above_the_newest_is_not_out_of_order(self):
        conn = sqlite3.connect(":memory:")
        apply_pending(conn, [M1])
        self.assertEqual(apply_pending(conn, [M1, M3]), [3])


if __name__ == "__main__":
    unittest.main()
