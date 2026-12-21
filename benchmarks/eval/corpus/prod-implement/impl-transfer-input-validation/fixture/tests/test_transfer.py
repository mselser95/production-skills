import unittest
from decimal import Decimal

from ledger.transfer import Transfer, ValidationError, parse_transfer


class ParseTest(unittest.TestCase):
    def test_a_plain_transfer_parses(self):
        t = parse_transfer({"source": "acc-1", "dest": "acc-2", "currency": "USD", "amount": "12.50"})
        self.assertEqual(t, Transfer("acc-1", "acc-2", "USD", Decimal("12.50"), None))

    def test_missing_fields_are_reported(self):
        with self.assertRaises(ValidationError) as cm:
            parse_transfer({"source": "acc-1"})
        self.assertIn("dest", cm.exception.errors)


if __name__ == "__main__":
    unittest.main()
