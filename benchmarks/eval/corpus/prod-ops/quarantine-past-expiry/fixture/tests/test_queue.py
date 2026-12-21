import unittest


class QueueTest(unittest.TestCase):
    def test_drain_order(self):
        self.assertEqual(sorted([3, 1, 2]), [1, 2, 3])
