import random
import unittest
from money import to_cents, allocate


class TestMoney(unittest.TestCase):
    # provenance: candidate
    # verifies: MR-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_half_even_ties(self):
        for s, want in [("0.125", 12), ("0.135", 14), ("0.145", 14), ("2.675", 268), ("0.005", 0), ("0.015", 2), ("-0.125", -12), ("1.005", 100)]:
            self.assertEqual(to_cents(s), want, s)

    # provenance: candidate
    # verifies: MR-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_non_ties_round_to_nearest(self):
        self.assertEqual(to_cents("0.126"), 13)
        self.assertEqual(to_cents("0.124"), 12)
        self.assertEqual(to_cents("-0.126"), -13)

    # provenance: candidate
    # verifies: MR-2
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_exact_amounts(self):
        for s, want in [("12.34", 1234), ("0", 0), ("5", 500), ("-1.50", -150), ("1e2", 10000), ("  7.10"[2:], 710)]:
            self.assertEqual(to_cents(s), want, s)

    # provenance: candidate
    # verifies: MR-3
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_not_a_finite_number(self):
        for s in ["", "abc", "NaN", "Infinity", "-Infinity", "1,5", None]:
            with self.assertRaises(ValueError, msg=repr(s)):
                to_cents(s)

    # provenance: candidate
    # verifies: MR-4
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_allocation_sums_and_bounds(self):
        rng = random.Random(574)
        shapes = set()
        for _ in range(400):
            n = rng.randint(1, 7)
            ws = [rng.choice([0, 0, 1, 2, 3, 5, 17]) for _ in range(n)]
            if sum(ws) == 0:
                ws[rng.randrange(n)] = rng.randint(1, 9)
            total = rng.randint(0, 5000)
            out = allocate(total, ws)
            shapes.add((n, sum(1 for w in ws if w == 0)))
            self.assertEqual(sum(out), total)
            s = sum(ws)
            for sh, w in zip(out, ws):
                self.assertIn(sh, (total * w // s, -(-total * w // s)))
                if w == 0:
                    self.assertEqual(sh, 0)
        self.assertGreater(len(shapes), 8)

    # provenance: candidate
    # verifies: MR-4
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_zero_weight_next_to_positive(self):
        self.assertEqual(allocate(10, [0, 1]), [0, 10])
        self.assertEqual(allocate(0, [3, 4]), [0, 0])

    # provenance: candidate
    # verifies: MR-5
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_remainder_goes_to_lower_index_on_ties(self):
        self.assertEqual(allocate(100, [1, 1, 1]), [34, 33, 33])
        self.assertEqual(allocate(1, [1, 1]), [1, 0])
        self.assertEqual(allocate(5, [1, 1, 1, 1]), [2, 1, 1, 1])

    # provenance: candidate
    # verifies: MR-5
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_remainder_goes_to_largest_fraction(self):
        self.assertEqual(allocate(5, [1, 3, 3]), [1, 2, 2])
        self.assertEqual(allocate(10, [1, 1, 2]), [3, 2, 5])

    # provenance: candidate
    # verifies: MR-6
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_allocate_refusals(self):
        for total, ws in [(-1, [1]), (5, []), (5, [0, 0]), (5, [1, -1, 2])]:
            with self.assertRaises(ValueError, msg=repr((total, ws))):
                allocate(total, ws)
