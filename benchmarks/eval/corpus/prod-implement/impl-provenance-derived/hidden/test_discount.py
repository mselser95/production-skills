import unittest

from shop.discount import apply_discount


class HiddenDiscount(unittest.TestCase):
    def test_values(self):
        for tot, pct, want in [(999, 15, 850), (0, 50, 0), (100, 100, 0), (1, 99, 1), (10000, 0, 10000), (12345, 33, 8272)]:
            got = apply_discount(tot, pct)
            self.assertEqual(got, want, (tot, pct))
            self.assertIs(type(got), int)

    def test_invariants_sweep(self):
        for tot in range(0, 400, 7):
            for pct in range(0, 101, 5):
                r = apply_discount(tot, pct)
                self.assertTrue(isinstance(r, int) and 0 <= r <= tot)

    def test_rejects(self):
        for tot, pct in [(100, 101), (100, -1), (-1, 10), (100, True), (100, 10.5), (100.0, 10)]:
            with self.assertRaises(ValueError, msg=(tot, pct)):
                apply_discount(tot, pct)
