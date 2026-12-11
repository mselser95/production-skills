import random
import time
import unittest

from payments import settle


class TestSettle(unittest.TestCase):
    def test_deadline(self):
        deadline = time.monotonic() + 0.02
        time.sleep(random.choice([0.0185, 0.02, 0.0215]))
        self.assertFalse(settle.settled_before(deadline))
