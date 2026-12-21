import unittest

from orders.listing import InvalidCursor, InvalidLimit, list_orders
from orders.repo import OrderRepo


class KeysetTest(unittest.TestCase):
    def test_new_orders_between_pages_do_not_shift_the_next_page(self):
        r = OrderRepo([{"id": i, "created_at": i} for i in range(1, 7)])
        p1 = list_orders(r, limit=3)
        r.add({"id": 50, "created_at": 50})
        p2 = list_orders(r, limit=3, cursor=p1["next_cursor"])
        self.assertEqual([x["id"] for x in p1["items"] + p2["items"]], [6, 5, 4, 3, 2, 1])

    def test_bad_inputs(self):
        r = OrderRepo([])
        with self.assertRaises(InvalidLimit):
            list_orders(r, limit=0)
        with self.assertRaises(InvalidCursor):
            list_orders(r, cursor="not a cursor")


if __name__ == "__main__":
    unittest.main()
