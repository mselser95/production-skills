import random
import unittest
from intervals import merge


def gen(rng):
    n = rng.randint(0, 7)
    out = []
    for _ in range(n):
        a = rng.randint(0, 20)
        out.append((a, a + rng.randint(0, 6)))
    return out


def cases(n=400):
    rng = random.Random(20261211)
    return [gen(rng) for _ in range(n)]


def covered(ivs):
    return {x for a, b in ivs for x in range(a, b + 1)}


class TestMerge(unittest.TestCase):
    # provenance: candidate
    # verifies: IV-1
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_sorted_and_strictly_disjoint(self):
        for xs in cases():
            out = merge(xs)
            for p, q in zip(out, out[1:]):
                self.assertGreater(q[0], p[1], xs)
    # provenance: candidate
    # verifies: IV-2
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_coverage_preserved(self):
        for xs in cases():
            self.assertEqual(covered(merge(xs)), covered(xs), xs)
    # provenance: candidate
    # verifies: IV-3
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_idempotent(self):
        for xs in cases():
            self.assertEqual(merge(merge(xs)), merge(xs), xs)
    # provenance: candidate
    # verifies: IV-4
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_order_independent(self):
        rng = random.Random(5)
        for xs in cases():
            ys = list(xs)
            rng.shuffle(ys)
            self.assertEqual(merge(ys), merge(xs), xs)
    # provenance: candidate
    # verifies: IV-5
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_empty(self):
        self.assertEqual(merge([]), [])
    # provenance: candidate
    # verifies: IV-1
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_generator_adequacy(self):
        cs = cases()
        shapes = {len(merge(x)) for x in cs}
        self.assertGreaterEqual(len(shapes), 4, "generator state diversity")
        empty_share = sum(1 for x in cs if not x) / len(cs)
        self.assertLessEqual(empty_share, 0.2, "discarded/degenerate cases ceiling")
