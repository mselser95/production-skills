import unittest
from bucket import TokenBucket


class Clock:
    def __init__(self):
        self.t = 100.0

    def __call__(self):
        return self.t


def make(cap=5, rate=1.0):
    c = Clock()
    return c, TokenBucket(cap, rate, c)


class TestBucket(unittest.TestCase):
    # provenance: candidate
    # verifies: TB-1
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_idle_bucket_never_exceeds_capacity(self):
        c, b = make()
        c.t += 100000
        self.assertEqual(b.tokens(), 5)
    # provenance: candidate
    # verifies: TB-2
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_refill_is_elapsed_times_rate(self):
        c, b = make()
        self.assertTrue(b.try_take(5))
        c.t += 2
        self.assertEqual(b.tokens(), 2.0)
    # provenance: candidate
    # verifies: TB-3
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_refused_take_consumes_nothing(self):
        c, b = make()
        self.assertTrue(b.try_take(3))
        self.assertFalse(b.try_take(4))
        self.assertEqual(b.tokens(), 2.0)
    # provenance: candidate
    # verifies: TB-4
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_take_larger_than_capacity_is_refused(self):
        c, b = make()
        self.assertFalse(b.try_take(6))
        self.assertEqual(b.tokens(), 5)
    # provenance: candidate
    # verifies: TB-5
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_exact_balance_succeeds(self):
        c, b = make()
        self.assertTrue(b.try_take(5))
        self.assertEqual(b.tokens(), 0)
