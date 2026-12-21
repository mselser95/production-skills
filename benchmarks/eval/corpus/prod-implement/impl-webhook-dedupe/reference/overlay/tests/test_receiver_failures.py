import unittest

from hooks.receiver import Receiver


class FailureTest(unittest.TestCase):
    def test_failed_apply_is_not_remembered(self):
        calls = []

        def apply(ev):
            calls.append(ev["id"])
            if len(calls) == 1:
                raise RuntimeError("boom")

        r = Receiver(apply)
        with self.assertRaises(RuntimeError):
            r.handle({"id": "e1", "type": "t"})
        self.assertEqual(r.handle({"id": "e1", "type": "t"}), "applied")
        self.assertEqual(len(calls), 2)

    def test_id_is_required(self):
        with self.assertRaises(ValueError):
            Receiver(lambda e: None).handle({"type": "t"})


if __name__ == "__main__":
    unittest.main()
