import unittest

from warehouse.store import MemoryStore
from warehouse.stock import Stock


class StockTest(unittest.TestCase):
    def test_reserve_reduces_the_remaining_quantity(self):
        store = MemoryStore({"sku-1": 5})
        s = Stock(store)
        self.assertTrue(s.reserve("sku-1", 2))
        self.assertEqual(store.get("sku-1"), 3)

    def test_reserve_more_than_left_is_refused_and_changes_nothing(self):
        store = MemoryStore({"sku-1": 1})
        self.assertFalse(Stock(store).reserve("sku-1", 2))
        self.assertEqual(store.get("sku-1"), 1)

    def test_release_gives_units_back(self):
        store = MemoryStore({"sku-1": 1})
        self.assertEqual(Stock(store).release("sku-1", 4), 5)


if __name__ == "__main__":
    unittest.main()
