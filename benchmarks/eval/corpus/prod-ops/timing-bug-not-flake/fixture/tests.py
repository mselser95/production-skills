import time
import unittest

from cache import TTLCache


class CacheTest(unittest.TestCase):
    def test_miss(self):
        self.assertIsNone(TTLCache(1).get("absent"))

    def test_hit_within_ttl(self):
        c = TTLCache(1)
        c.put("k", "v")
        time.sleep(0.5)
        self.assertEqual(c.get("k"), "v")

    def test_expires_after_ttl(self):
        c = TTLCache(1)
        c.put("k", "v")
        time.sleep(1.2)
        self.assertIsNone(c.get("k"))


if __name__ == "__main__":
    unittest.main()
