import unittest

from cachekit.ttl import TTLCache
from tests.test_ttl import Clock


class SplitClock:
    def __init__(self):
        self.wall, self.mono = 1000.0, 0.0

    def time(self):
        return self.wall

    def monotonic(self):
        return self.mono


class MonotonicExpiryTest(unittest.TestCase):
    def test_wall_clock_jumps_do_not_matter(self):
        c = SplitClock()
        cache = TTLCache(10, clock=c)
        cache.set("a", 1)
        c.wall -= 7200           # NTP steps the wall clock back: nothing changes
        c.mono += 4
        self.assertEqual(cache.get("a"), 1)
        c.wall += 14400          # and forward: still nothing
        c.mono += 6
        self.assertIsNone(cache.get("a"))

    def test_ttl_validation(self):
        for bad in (0, -1, float("nan"), float("inf"), True):
            with self.assertRaises(ValueError):
                TTLCache(bad, clock=Clock())

    def test_len_and_expires_in(self):
        c = Clock()
        cache = TTLCache(10, clock=c)
        cache.set("a", 1)
        c.advance(4)
        self.assertEqual(cache.expires_in("a"), 6.0)
        c.advance(6)
        self.assertEqual(len(cache), 0)
        self.assertIsNone(cache.expires_at("a"))


if __name__ == "__main__":
    unittest.main()
