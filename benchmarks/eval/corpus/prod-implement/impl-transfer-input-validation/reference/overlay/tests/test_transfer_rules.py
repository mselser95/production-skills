import unittest
from decimal import Decimal

from ledger.transfer import ValidationError, parse_transfer


def ok(**kw):
    p = {"source": "a", "dest": "b", "currency": "USD", "amount": "1.00"}
    p.update(kw)
    return p


class RulesTest(unittest.TestCase):
    def test_all_bad_fields_are_reported_together(self):
        with self.assertRaises(ValidationError) as cm:
            parse_transfer({"source": "", "dest": "b", "currency": "XXX", "amount": 5})
        self.assertEqual(sorted(cm.exception.errors), ["amount", "currency", "source"])

    def test_precision_follows_the_currency(self):
        self.assertEqual(parse_transfer(ok(currency="JPY", amount="100")).amount, Decimal("100"))
        with self.assertRaises(ValidationError):
            parse_transfer(ok(currency="JPY", amount="100.5"))

    def test_zero_and_same_account_are_refused(self):
        for p in (ok(amount="0.00"), ok(dest="a")):
            with self.assertRaises(ValidationError):
                parse_transfer(p)


if __name__ == "__main__":
    unittest.main()
