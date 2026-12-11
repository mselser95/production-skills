import unittest

from shop.validate import parse_qty


class HiddenParseQty(unittest.TestCase):
    def test_accepts(self):
        for s, want in [("1", 1), (" 12 ", 12), ("999", 999), ("007", 7), ("\t5\n", 5)]:
            self.assertEqual(parse_qty(s), want, s)

    def test_rejects_with_input_in_message(self):
        for s in ["0", "1000", "-3", "+5", "1_0", "1.5", "", "   ", "abc", "٣", "１２", "1e2", "0x10", "12 3"]:
            with self.assertRaises(ValueError) as cm:
                parse_qty(s)
            self.assertIn(s, str(cm.exception), repr(s))


if __name__ == "__main__":
    unittest.main()
