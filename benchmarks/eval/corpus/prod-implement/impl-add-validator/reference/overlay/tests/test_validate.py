import unittest

from shop.validate import parse_qty


class ParseQtyTest(unittest.TestCase):
    # provenance: candidate
    # verifies: -
    # author: prod-implement@2026-12-11
    # ttl: 2026-12-31
    # pinning: true
    def test_plain_value(self):
        self.assertEqual(parse_qty(" 12 "), 12)

    # provenance: candidate
    # verifies: -
    # author: prod-implement@2026-12-11
    # ttl: 2026-12-31
    def test_rejects_non_ascii_and_signs(self):
        for s in ["٣", "+5", "1_0", "0", "1000", ""]:
            with self.assertRaises(ValueError):
                parse_qty(s)


if __name__ == "__main__":
    unittest.main()
