import unittest

from harness import call


def apply(pairs):
    got = call("apply", pairs=[list(p) for p in pairs])
    assert len(got) == len(pairs)
    return got


class HiddenDiscount(unittest.TestCase):
    def test_values(self):
        cases = [(999, 15, 850), (0, 50, 0), (100, 100, 0), (1, 99, 1), (10000, 0, 10000), (12345, 33, 8272)]
        for (tot, pct, want), g in zip(cases, apply([(t, p) for t, p, _ in cases])):
            self.assertEqual(g.get("v"), want, (tot, pct))
            self.assertIs(g.get("is_int"), True)

    def test_invariants_sweep(self):
        pairs = [(tot, pct) for tot in range(0, 400, 7) for pct in range(0, 101, 5)]
        for (tot, pct), g in zip(pairs, apply(pairs)):
            self.assertTrue(g.get("is_int") is True and 0 <= g["v"] <= tot, (tot, pct))

    def test_rejects(self):
        pairs = [(100, 101), (100, -1), (-1, 10), (100, True), (100, 10.5), (100.0, 10)]
        for p, g in zip(pairs, apply(pairs)):
            self.assertEqual(g.get("exc"), "ValueError", p)
