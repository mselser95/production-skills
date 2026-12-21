import unittest

import pricing
import receipt


class PricingTest(unittest.TestCase):
    def test_tax_rounds_half_up(self):
        self.assertEqual(pricing.tax(1070), 86)

    def test_discount(self):
        self.assertEqual(pricing.discount(1000, 15), 850)

    def test_net(self):
        self.assertEqual(pricing.net(10000, 10), 9720)


class ReceiptTest(unittest.TestCase):
    def test_line(self):
        self.assertEqual(receipt.line("total", 10000, 10), "total: 97.20")


if __name__ == "__main__":
    unittest.main()
