import unittest

import checkout
from util import money


class MoneyTest(unittest.TestCase):
    def test_cents(self):
        self.assertEqual(money.cents(1.5), 150)

    def test_label(self):
        self.assertEqual(checkout.label(1505), "$15.05")


class CheckoutTest(unittest.TestCase):
    def test_subtotal(self):
        self.assertEqual(checkout.subtotal([100, 250]), 350)

    def test_with_tax(self):
        self.assertEqual(checkout.with_tax(1000), 1080)


if __name__ == "__main__":
    unittest.main()
