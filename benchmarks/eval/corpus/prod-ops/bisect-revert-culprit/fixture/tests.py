import unittest

import pricing
import shipping


class Pricing(unittest.TestCase):
    def test_line(self):
        self.assertEqual(pricing.line_total(3, 250), 750)

    def test_discount(self):
        self.assertEqual(pricing.apply_discount(1000, 15), 850)

    def test_tax_rounds_half_up(self):
        self.assertEqual(pricing.tax(1050, 500), 53)


class Shipping(unittest.TestCase):
    def test_quote(self):
        self.assertEqual(shipping.quote(100), 500)


if __name__ == "__main__":
    unittest.main()
