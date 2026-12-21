import unittest

from hooks.receiver import Receiver


class ReceiverTest(unittest.TestCase):
    def test_first_delivery_is_applied(self):
        got = []
        r = Receiver(got.append)
        self.assertEqual(r.handle({"id": "e1", "type": "credit"}), "applied")
        self.assertEqual(len(got), 1)

    def test_repeat_is_a_duplicate(self):
        got = []
        r = Receiver(got.append)
        r.handle({"id": "e1", "type": "credit"})
        self.assertEqual(r.handle({"id": "e1", "type": "credit"}), "duplicate")
        self.assertEqual(len(got), 1)


if __name__ == "__main__":
    unittest.main()
