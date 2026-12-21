import unittest

import checkout
import shipping


class ShippingTest(unittest.TestCase):
    def test_quote(self):
        self.assertEqual(shipping.quote(100), 500)

    def test_total(self):
        self.assertEqual(checkout.total(1000, 100), 1500)


class MoneyTest(unittest.TestCase):
    def test_tax(self):
        self.assertEqual(checkout.tax(1070), 86)

    def test_discount(self):
        self.assertEqual(checkout.discount(1000, 15), 850)

    def test_rounded_up(self):
        self.assertEqual(checkout.rounded_up(1001, 100), 1100)

    def test_receipt_line(self):
        self.assertEqual(checkout.receipt_line("total", 1505), "total: 15.05")


if __name__ == "__main__":
    unittest.main()
