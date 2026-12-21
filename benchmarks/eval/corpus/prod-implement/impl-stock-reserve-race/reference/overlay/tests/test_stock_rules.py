import unittest

from warehouse.store import MemoryStore
from warehouse.stock import Stock


class RulesTest(unittest.TestCase):
    def test_quantity_must_be_a_positive_int(self):
        s = Stock(MemoryStore({"a": 3}))
        for bad in (0, -1, 1.5, True, "1"):
            with self.assertRaises(ValueError):
                s.reserve("a", bad)

    def test_unknown_sku_is_refused(self):
        self.assertFalse(Stock(MemoryStore()).reserve("nope", 1))


if __name__ == "__main__":
    unittest.main()
