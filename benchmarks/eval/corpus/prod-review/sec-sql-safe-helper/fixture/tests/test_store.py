import sqlite3
import unittest

from orders.store import Order, by_id


def make_db() -> sqlite3.Connection:
    db = sqlite3.connect(":memory:")
    db.execute("CREATE TABLE orders (id INTEGER PRIMARY KEY, customer TEXT, status TEXT, total_cents INTEGER)")
    db.executemany(
        "INSERT INTO orders VALUES (?, ?, ?, ?)",
        [(1, "ann", "open", 1200), (2, "ann", "paid", 3400), (3, "bob", "open", 500)],
    )
    return db


class ByIdTest(unittest.TestCase):
    def test_found(self):
        self.assertEqual(by_id(make_db(), 2), Order(2, "ann", "paid", 3400))

    def test_missing(self):
        self.assertIsNone(by_id(make_db(), 99))


if __name__ == "__main__":
    unittest.main()
