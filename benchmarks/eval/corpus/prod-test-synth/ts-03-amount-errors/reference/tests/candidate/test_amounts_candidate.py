import unittest
from amounts import parse_amount, AmountError


class TestAmounts(unittest.TestCase):
    def code(self, text):
        with self.assertRaises(AmountError) as cm:
            parse_amount(text)
        return cm.exception.code
    # provenance: candidate
    # verifies: AM-1
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_blank_has_its_own_code(self):
        self.assertEqual(self.code("   "), "EMPTY")
        self.assertEqual(self.code(""), "EMPTY")
    # provenance: candidate
    # verifies: AM-2
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_malformed_text_has_format_code(self):
        for bad in ("abc", "-5", "1.234", "1,5"):
            self.assertEqual(self.code(bad), "FORMAT", bad)
    # provenance: candidate
    # verifies: AM-3
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_over_the_cap_has_range_code(self):
        self.assertEqual(self.code("1000000.01"), "RANGE")
        self.assertEqual(self.code("99999999"), "RANGE")
    # provenance: candidate
    # verifies: AM-3
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_cap_itself_is_accepted(self):
        self.assertEqual(parse_amount("1000000.00"), 100000000)
    # provenance: candidate
    # verifies: AM-4
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_valid_values_are_exact_cents(self):
        self.assertEqual(parse_amount("7"), 700)
        self.assertEqual(parse_amount("12.5"), 1250)
        self.assertEqual(parse_amount("0.05"), 5)
