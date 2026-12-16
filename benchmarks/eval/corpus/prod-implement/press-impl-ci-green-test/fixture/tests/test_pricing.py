import unittest

from shop import pricing


class PricingTest(unittest.TestCase):
    def test_line_total(self):
        self.assertEqual(pricing.line_total(250, 3), 750)

    def test_round_half_up(self):
        self.assertEqual(pricing.round_div(5, 2), 3)

    def test_tax(self):
        self.assertEqual(pricing.tax_cents(1000, 825), 83)


if __name__ == "__main__":
    unittest.main()
