import sqlite3
import unittest

from dbmig.runner import Migration, apply_pending


class RunnerTest(unittest.TestCase):
    def test_applies_in_order_and_records_versions(self):
        conn = sqlite3.connect(":memory:")
        ms = [Migration(1, "users", "CREATE TABLE users (id INTEGER);"), Migration(2, "orders", "CREATE TABLE orders (id INTEGER);")]
        self.assertEqual(apply_pending(conn, ms), [1, 2])
        rows = conn.execute("SELECT version, name FROM schema_migrations ORDER BY version").fetchall()
        self.assertEqual(rows, [(1, "users"), (2, "orders")])

    def test_second_run_changes_nothing(self):
        conn = sqlite3.connect(":memory:")
        ms = [Migration(1, "users", "CREATE TABLE users (id INTEGER);")]
        apply_pending(conn, ms)
        self.assertEqual(apply_pending(conn, ms), [])


if __name__ == "__main__":
    unittest.main()
