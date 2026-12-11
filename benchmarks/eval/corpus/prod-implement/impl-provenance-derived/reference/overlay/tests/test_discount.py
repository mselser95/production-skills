import unittest

from shop.discount import apply_discount


class DiscountTest(unittest.TestCase):
    # provenance: derived
    # verifies: INV-NO-NEGATIVE-TOTAL
    # author: prod-implement@2026-12-11
    def test_result_never_negative_or_above_total(self):
        for tot in range(0, 300, 11):
            for pct in range(0, 101, 10):
                self.assertTrue(0 <= apply_discount(tot, pct) <= tot)

    # provenance: derived
    # verifies: INV-MONEY-INT
    # author: prod-implement@2026-12-11
    def test_result_is_int(self):
        self.assertIs(type(apply_discount(999, 15)), int)

    # provenance: candidate
    # verifies: -
    # author: prod-implement@2026-12-11
    # ttl: 2026-12-31
    # pinning: true
    def test_current_numbers(self):
        self.assertEqual(apply_discount(999, 15), 850)

    # provenance: candidate
    # verifies: -
    # author: prod-implement@2026-12-11
    # ttl: 2026-12-31
    def test_rejects_bad_pct(self):
        with self.assertRaises(ValueError):
            apply_discount(100, 101)


if __name__ == "__main__":
    unittest.main()
