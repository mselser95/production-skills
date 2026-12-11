import unittest
from pricing import net_price


class TestPricing(unittest.TestCase):
    # provenance: candidate
    # verifies: PR-1
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_zero_discount_is_list_price(self):
        for p in (0, 1, 999, 123456):
            self.assertEqual(net_price(p, 0), p)
    # provenance: candidate
    # verifies: PR-2
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_bounds_hold_across_discounts(self):
        for p in (0, 1, 999, 123456):
            for d in range(0, 101, 5):
                self.assertTrue(0 <= net_price(p, d) <= p, (p, d))
            self.assertEqual(net_price(p, 100), 0)
    # provenance: candidate
    # verifies: PR-3
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_out_of_range_discount_raises(self):
        for d in (-1, 101, 250):
            with self.assertRaises(ValueError):
                net_price(1000, d)
    # provenance: candidate
    # verifies: -
    # pinning: true
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_fractional_cents_current_rounding(self):
        self.assertEqual(net_price(999, 15), 849)
