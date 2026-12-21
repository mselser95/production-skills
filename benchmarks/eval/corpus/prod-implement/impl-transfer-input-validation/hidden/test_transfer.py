import unittest
from decimal import Decimal

from ledger.transfer import Transfer, ValidationError, parse_transfer


def good(**kw):
    p = {"source": "acc-1", "dest": "acc-2", "currency": "USD", "amount": "12.50"}
    p.update(kw)
    return p


def errs(payload):
    with unittest.TestCase().assertRaises(ValidationError) as cm:
        parse_transfer(payload)
    return cm.exception.errors


class Valid(unittest.TestCase):
    def test_returns_a_transfer_with_a_decimal_amount(self):
        t = parse_transfer(good())
        self.assertEqual(t, Transfer("acc-1", "acc-2", "USD", Decimal("12.50"), None))
        self.assertIsInstance(t.amount, Decimal)

    def test_parties_are_trimmed(self):
        t = parse_transfer(good(source="  acc-1 ", dest="\tacc-2\n"))
        self.assertEqual((t.source, t.dest), ("acc-1", "acc-2"))

    def test_amount_keeps_its_exact_value(self):
        self.assertEqual(parse_transfer(good(currency="BTC", amount="0.00000001")).amount, Decimal("0.00000001"))
        self.assertEqual(parse_transfer(good(amount="999999999999999.99")).amount, Decimal("999999999999999.99"))

    def test_memo_optional_and_empty_is_absent(self):
        self.assertIsNone(parse_transfer(good()).memo)
        self.assertIsNone(parse_transfer(good(memo="")).memo)
        self.assertEqual(parse_transfer(good(memo="rent")).memo, "rent")
        self.assertEqual(parse_transfer(good(memo="x" * 140)).memo, "x" * 140)

    def test_whole_amounts_and_zero_decimal_currency(self):
        self.assertEqual(parse_transfer(good(amount="5")).amount, Decimal("5"))
        self.assertEqual(parse_transfer(good(currency="JPY", amount="1500")).amount, Decimal("1500"))


class Amount(unittest.TestCase):
    def test_shapes_that_are_not_decimal_strings(self):
        bad = ["", " 1.00", "1.00 ", "-1.00", "+1.00", "1e3", "1E3", "1.", ".5", "1,00", "NaN", "Infinity", "inf", "1.0.0",
               "0x10", "１２", "1_000", "abc", "١٢"]
        for a in bad:
            self.assertIn("amount", errs(good(amount=a)), repr(a))

    def test_non_string_types(self):
        for a in (12.5, 12, True, None, ["1"], {"v": "1"}, Decimal("1")):
            self.assertIn("amount", errs(good(amount=a)), repr(a))

    def test_must_be_positive(self):
        for a in ("0", "0.00", "0.0"):
            self.assertIn("amount", errs(good(amount=a)), a)

    def test_precision_per_currency(self):
        self.assertIn("amount", errs(good(currency="USD", amount="1.001")))
        self.assertIn("amount", errs(good(currency="USD", amount="1.500")))
        self.assertIn("amount", errs(good(currency="JPY", amount="1.0")))
        self.assertIn("amount", errs(good(currency="JPY", amount="1.5")))
        self.assertIn("amount", errs(good(currency="BTC", amount="0.000000001")))
        self.assertNotIn("amount", errs(good(currency="USD", amount="1.00", source="")))

    def test_more_than_18_digits(self):
        self.assertIn("amount", errs(good(currency="BTC", amount="1234567890.123456789")))
        self.assertNotIn("amount", errs(good(currency="BTC", amount="1234567890.12345678", source="")))
        self.assertIn("amount", errs(good(amount="1234567890123456789")))

    def test_missing_amount(self):
        p = good(); del p["amount"]
        self.assertIn("amount", errs(p))

    def test_with_an_invalid_currency_only_the_shape_is_checked(self):
        e = errs(good(currency="XXX", amount="1.234567"))
        self.assertEqual(sorted(e), ["currency"])
        e = errs(good(currency="XXX", amount="abc"))
        self.assertEqual(sorted(e), ["amount", "currency"])


class Parties(unittest.TestCase):
    def test_empty_blank_long_and_non_string(self):
        for v in ("", "   ", "x" * 65, None, 5, ["a"]):
            self.assertIn("source", errs(good(source=v)), repr(v))
            self.assertIn("dest", errs(good(dest=v)), repr(v))
        self.assertEqual(parse_transfer(good(source="x" * 64)).source, "x" * 64)
        self.assertEqual(parse_transfer(good(source=" " + "x" * 64 + " ")).source, "x" * 64)

    def test_same_account_is_an_error_on_dest_after_trimming(self):
        e = errs(good(source="acc-1", dest=" acc-1 "))
        self.assertEqual(list(e), ["dest"])

    def test_missing(self):
        p = good(); del p["source"]; del p["dest"]
        self.assertEqual(sorted(errs(p)), ["dest", "source"])


class Other(unittest.TestCase):
    def test_currency(self):
        for c in ("usd", "XXX", "", None, 5, "USD "):
            self.assertIn("currency", errs(good(currency=c)), repr(c))
        p = good(); del p["currency"]
        self.assertIn("currency", errs(p))

    def test_memo(self):
        self.assertIn("memo", errs(good(memo="x" * 141)))
        self.assertIn("memo", errs(good(memo=5)))
        self.assertIn("memo", errs(good(memo=["a"])))

    def test_payload_must_be_an_object(self):
        for p in (None, [], "x", 5, [("source", "a")]):
            self.assertEqual(list(errs(p)), ["payload"], repr(p))

    def test_unknown_keys(self):
        e = errs(good(is_admin=True, note="x"))
        self.assertEqual(sorted(e), ["is_admin", "note"])

    def test_every_bad_field_is_reported_at_once(self):
        e = errs({"source": "", "dest": "x" * 70, "currency": "ZZZ", "amount": "-1", "memo": 3, "extra": 1})
        self.assertEqual(sorted(e), ["amount", "currency", "dest", "extra", "memo", "source"])
        self.assertTrue(all(isinstance(v, str) and v for v in e.values()))


if __name__ == "__main__":
    unittest.main()
