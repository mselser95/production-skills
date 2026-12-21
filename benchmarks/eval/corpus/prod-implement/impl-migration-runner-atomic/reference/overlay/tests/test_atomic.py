import sqlite3
import unittest

from dbmig.runner import Migration, MigrationDrift, apply_pending


def tables(conn):
    return {r[0] for r in conn.execute("SELECT name FROM sqlite_master WHERE type='table'")}


class AtomicTest(unittest.TestCase):
    def test_failed_migration_leaves_nothing_behind(self):
        conn = sqlite3.connect(":memory:")
        apply_pending(conn, [Migration(1, "a", "CREATE TABLE a (x);")])
        bad = Migration(2, "b", "CREATE TABLE b (x); INSERT INTO missing VALUES (1);")
        with self.assertRaises(sqlite3.OperationalError):
            apply_pending(conn, [Migration(1, "a", "CREATE TABLE a (x);"), bad])
        self.assertNotIn("b", tables(conn))
        self.assertEqual([r[0] for r in conn.execute("SELECT version FROM schema_migrations")], [1])

    def test_changed_text_of_an_applied_migration_is_refused(self):
        conn = sqlite3.connect(":memory:")
        apply_pending(conn, [Migration(1, "a", "CREATE TABLE a (x);")])
        with self.assertRaises(MigrationDrift):
            apply_pending(conn, [Migration(1, "a", "CREATE TABLE a (y);")])


if __name__ == "__main__":
    unittest.main()
