import unittest

import orders


class Orders(unittest.TestCase):
    def test_total_includes_tax(self):
        self.assertEqual(orders.order_total([{"cents": 100}]), 110)
