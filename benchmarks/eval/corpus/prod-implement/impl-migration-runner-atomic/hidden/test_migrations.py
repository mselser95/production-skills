import hashlib
import unittest

from harness import call

M1 = [1, "users", "CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT);"]
M2 = [2, "orders", "CREATE TABLE orders (id INTEGER PRIMARY KEY, user_id INTEGER);\nCREATE INDEX orders_user ON orders (user_id);"]
M3 = [3, "audit", "CREATE TABLE audit (id INTEGER PRIMARY KEY);\nINSERT INTO audit (id) VALUES (1);"]


def sha(m):
    return hashlib.sha256(m[2].encode("utf-8")).hexdigest()


def session(*steps, **kw):
    return call("session", steps=list(steps), **kw)


class Basics(unittest.TestCase):
    def test_returns_applied_versions_and_records_name_and_checksum(self):
        d = session([M1, M2])
        s = d["steps"][0]
        self.assertEqual(s["ret"], [1, 2])
        rows = s["state"]["rows"]
        self.assertEqual(rows[0], [1, "users", sha(M1)])
        self.assertEqual(rows[1][:2], [2, "orders"])
        self.assertEqual(rows[1][2], sha(M2))
        self.assertTrue({"users", "orders"} <= set(s["state"]["tables"]))
        self.assertFalse(s["state"]["in_tx"])

    def test_rerun_is_a_noop(self):
        d = session([M1, M2], [M1, M2])
        self.assertEqual(d["steps"][1]["ret"], [])
        self.assertEqual(d["final"]["versions"], [1, 2])

    def test_only_new_ones_are_applied_later(self):
        d = call("session", steps=[[M1], [M1, M2, M3]], extra_query="SELECT id FROM audit")
        self.assertEqual(d["steps"][1]["ret"], [2, 3])
        self.assertEqual(d["steps"][1]["extra"], [[1]])

    def test_applied_in_ascending_order_whatever_the_input_order(self):
        d = session([M3, M1, M2])
        self.assertEqual(d["steps"][0]["ret"], [1, 2, 3])
        self.assertEqual(d["final"]["versions"], [1, 2, 3])

    def test_empty_list(self):
        self.assertEqual(session([])["steps"][0]["ret"], [])

    def test_works_on_a_file_database_across_connections(self):
        d = session([M1], [M1, M2], file=True)
        self.assertEqual(d["steps"][1]["ret"], [2])
        self.assertEqual(d["final"]["versions"], [1, 2])


class Atomicity(unittest.TestCase):
    BAD = [2, "orders", "CREATE TABLE orders (id INTEGER);\nINSERT INTO orders (id) VALUES (1);\nINSERT INTO no_such_table VALUES (1);"]

    def test_failure_rolls_back_the_whole_migration_and_raises_the_original_error(self):
        s = session([M1, self.BAD, M3])["steps"][0]
        self.assertIn("OperationalError", s.get("exc", []))
        self.assertIn("no_such_table", s["msg"])
        self.assertNotIn("orders", s["state"]["tables"])
        self.assertNotIn("audit", s["state"]["tables"])
        self.assertEqual(s["state"]["versions"], [1])
        self.assertIn("users", s["state"]["tables"])
        self.assertFalse(s["state"]["in_tx"])

    def test_fixed_migration_applies_after_a_failed_attempt(self):
        d = session([M1, self.BAD], [M1, M2, M3])
        self.assertIn("OperationalError", d["steps"][0].get("exc", []))
        self.assertEqual(d["steps"][1]["ret"], [2, 3])
        self.assertEqual(d["final"]["versions"], [1, 2, 3])

    def test_first_migration_failing_records_nothing(self):
        s = session([[1, "x", "CREATE TABLE t (a); SELECT * FROM nope;"]])["steps"][0]
        self.assertIn("OperationalError", s.get("exc", []))
        self.assertNotIn("t", s["state"]["tables"])
        self.assertEqual(s["state"]["versions"], [])

    def test_a_syntax_error_midway_also_rolls_back(self):
        s = session([[1, "x", "CREATE TABLE t (a); CREATE TABEL u (b);"]])["steps"][0]
        self.assertIn("Error", s.get("exc", []))
        self.assertNotIn("t", s["state"]["tables"])
        self.assertEqual(s["state"]["versions"], [])

    def test_name_with_a_quote_is_stored_verbatim(self):
        s = session([[1, "it's \"fine\"", "CREATE TABLE t (a);"]])["steps"][0]
        self.assertEqual(s["state"]["rows"][0][1], "it's \"fine\"")


class Guards(unittest.TestCase):
    def test_drift_is_refused_before_anything_applies(self):
        changed = [1, "users", "CREATE TABLE users (id INTEGER, extra TEXT);"]
        d = session([M1], [changed, M2])
        s = d["steps"][1]
        self.assertIn("MigrationDrift", s.get("exc", []))
        self.assertNotIn("orders", s["state"]["tables"])
        self.assertEqual(s["state"]["versions"], [1])

    def test_gap_fill_is_out_of_order_and_nothing_runs(self):
        extra = [4, "later", "CREATE TABLE later (a);"]
        s = session([M1, M3], [M1, M2, M3, extra])["steps"][1]
        self.assertIn("OutOfOrder", s.get("exc", []))
        self.assertNotIn("orders", s["state"]["tables"])
        self.assertNotIn("later", s["state"]["tables"])
        self.assertEqual(s["state"]["versions"], [1, 3])

    def test_duplicate_versions_are_a_value_error_and_run_nothing(self):
        s = session([M1, [1, "dup", "CREATE TABLE dup (a);"]])["steps"][0]
        self.assertIn("ValueError", s.get("exc", []))
        self.assertNotIn("users", s["state"]["tables"])
        self.assertNotIn("dup", s["state"]["tables"])

    def test_a_new_migration_above_the_newest_is_not_out_of_order(self):
        self.assertEqual(session([M1], [M1, M3])["steps"][1]["ret"], [3])


if __name__ == "__main__":
    unittest.main()
