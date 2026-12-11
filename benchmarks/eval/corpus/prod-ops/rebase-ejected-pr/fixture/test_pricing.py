import unittest

import checkout
import pricing


class Pricing(unittest.TestCase):
    def test_price(self):
        self.assertEqual(pricing.price({"cents": 250}), 250)

    def test_checkout_plain(self):
        self.assertEqual(checkout.checkout([{"cents": 100}, {"cents": 50}]), 150)
