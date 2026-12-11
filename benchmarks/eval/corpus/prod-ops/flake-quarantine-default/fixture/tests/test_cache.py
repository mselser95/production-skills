import random
import time
import unittest

import cache


class TestCache(unittest.TestCase):
    def test_expiry(self):
        c = cache.Cache(ttl=0.02)
        c.put("k", 1)
        time.sleep(random.choice([0.0185, 0.02, 0.0215]))
        self.assertIsNone(c.get("k"))
