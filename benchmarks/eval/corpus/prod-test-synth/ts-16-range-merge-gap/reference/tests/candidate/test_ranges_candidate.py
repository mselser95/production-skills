import random
import unittest
from ranges import merge_ranges, total_covered


def gen(rng, n=None, hi=30):
    out = []
    for _ in range(n if n is not None else rng.randint(0, 8)):
        a = rng.randint(0, hi)
        out.append((a, a + rng.choice([0, 1, 2, 3, 6])))
    return out


def points(rs):
    return {x for a, b in rs for x in range(a, b)}


class TestRanges(unittest.TestCase):
    # provenance: candidate
    # verifies: IM-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_overlap_and_touch_merge(self):
        self.assertEqual(merge_ranges([(1, 2), (2, 3)]), [(1, 3)])
        self.assertEqual(merge_ranges([(1, 5), (3, 8), (10, 12)]), [(1, 8), (10, 12)])
        self.assertEqual(merge_ranges([(1, 2), (3, 4)]), [(1, 2), (3, 4)])
        self.assertEqual(merge_ranges([]), [])

    # provenance: candidate
    # verifies: IM-2
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_gap_tolerance_is_inclusive(self):
        self.assertEqual(merge_ranges([(1, 2), (4, 6)], gap=2), [(1, 6)])
        self.assertEqual(merge_ranges([(1, 2), (4, 6)], gap=1), [(1, 2), (4, 6)])
        self.assertEqual(merge_ranges([(1, 2), (4, 6)], gap=0), [(1, 2), (4, 6)])
        self.assertEqual(merge_ranges([(1, 2), (2, 3)], gap=5), [(1, 3)])

    # provenance: candidate
    # verifies: IM-3
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_empty_ranges_vanish_and_never_bridge(self):
        self.assertEqual(merge_ranges([(5, 5)]), [])
        self.assertEqual(merge_ranges([(1, 2), (3, 3), (5, 6)], gap=1), [(1, 2), (5, 6)])
        self.assertEqual(merge_ranges([(1, 2), (2, 2)]), [(1, 2)])

    # provenance: candidate
    # verifies: IM-4
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_invalid_input_refused(self):
        with self.assertRaises(ValueError):
            merge_ranges([(3, 2)])
        with self.assertRaises(ValueError):
            merge_ranges([(1, 2), (9, 4)])
        with self.assertRaises(ValueError):
            merge_ranges([(1, 2)], gap=-1)

    # provenance: candidate
    # verifies: IM-6
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_contained_range_does_not_shrink(self):
        self.assertEqual(merge_ranges([(1, 10), (2, 3)]), [(1, 10)])
        self.assertEqual(merge_ranges([(1, 10), (2, 3), (4, 5)], gap=1), [(1, 10)])

    # provenance: candidate
    # verifies: IM-5
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_order_independent_and_idempotent(self):
        rng = random.Random(1616)
        shapes = set()
        for _ in range(300):
            rs = gen(rng)
            g = rng.choice([0, 0, 1, 2, 4])
            want = merge_ranges(rs, g)
            shapes.add((len(want), g))
            shuffled = list(rs)
            rng.shuffle(shuffled)
            self.assertEqual(merge_ranges(shuffled, g), want)
            self.assertEqual(merge_ranges(want, g), want)
        self.assertGreater(len(shapes), 12)

    # provenance: candidate
    # verifies: IM-1, IM-2, IM-6
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_output_shape_and_coverage_on_generated_lists(self):
        rng = random.Random(1617)
        for _ in range(300):
            rs = gen(rng)
            g = rng.choice([0, 1, 3])
            out = merge_ranges(rs, g)
            for a, b in out:
                self.assertLess(a, b)
            for (a1, b1), (a2, b2) in zip(out, out[1:]):
                self.assertGreater(a2 - b1, g)
            if g == 0:
                self.assertEqual(points(out), points(rs))
            else:
                self.assertTrue(points(rs) <= points(out))

    # provenance: candidate
    # verifies: IM-7
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_total_covered_counts_union(self):
        self.assertEqual(total_covered([(1, 4), (2, 6), (10, 11)]), 6)
        self.assertEqual(total_covered([]), 0)
        self.assertEqual(total_covered([(3, 3)]), 0)
        rng = random.Random(1618)
        for _ in range(150):
            rs = gen(rng)
            self.assertEqual(total_covered(rs), len(points(rs)))
