import unittest

from harness import call


class HiddenParseQty(unittest.TestCase):
    def test_accepts(self):
        cases = [("1", 1), (" 12 ", 12), ("999", 999), ("007", 7), ("\t5\n", 5)]
        got = call("parse", strings=[s for s, _ in cases])
        self.assertEqual(len(got), len(cases))
        for (s, want), g in zip(cases, got):
            self.assertEqual(g.get("v"), want, s)

    def test_rejects_with_input_in_message(self):
        bad = ["0", "1000", "-3", "+5", "1_0", "1.5", "", "   ", "abc", "٣", "１２", "1e2", "0x10", "12 3"]
        got = call("parse", strings=bad)
        self.assertEqual(len(got), len(bad))
        for s, g in zip(bad, got):
            self.assertEqual(g.get("exc"), "ValueError", repr(s))
            self.assertIn(s, g["msg"], repr(s))
