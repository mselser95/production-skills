import unittest

from cachekit.ttl import TTLCache


class Clock:
    def __init__(self):
        self.t = 1000.0

    def time(self):
        return self.t

    def monotonic(self):
        return self.t - 1000.0

    def advance(self, s):
        self.t += s


class TTLCacheBasics(unittest.TestCase):
    def test_set_get_and_expire(self):
        c = Clock()
        cache = TTLCache(10, clock=c)
        cache.set("a", 1)
        self.assertEqual(cache.get("a"), 1)
        c.advance(11)
        self.assertIsNone(cache.get("a"))

    def test_missing_key_gives_default(self):
        self.assertEqual(TTLCache(10, clock=Clock()).get("x", "d"), "d")


if __name__ == "__main__":
    unittest.main()
