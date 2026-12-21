import unittest
from decimal import Decimal

from harness import call


def good(**kw):
    p = {"source": "acc-1", "dest": "acc-2", "currency": "USD", "amount": "12.50"}
    p.update(kw)
    return p


def ok(payload):
    d = call("parse", payload=payload)
    if "transfer" not in d:
        raise AssertionError("the payload was refused: %r" % (d.get("errors"),))
    return d


def errs(payload):
    d = call("parse", payload=payload)
    if "errors" not in d:
        raise AssertionError("the payload was accepted, want ValidationError")
    return d["errors"]


def amount(payload):
    return Decimal(ok(payload)["transfer"]["amount"])


class Valid(unittest.TestCase):
    def test_returns_a_transfer_with_a_decimal_amount(self):
        d = ok(good())
        self.assertTrue(d["equals_expected"])
        self.assertTrue(d["transfer"]["amount_is_decimal"])

    def test_parties_are_trimmed(self):
        t = ok(good(source="  acc-1 ", dest="\tacc-2\n"))["transfer"]
        self.assertEqual((t["source"], t["dest"]), ("acc-1", "acc-2"))

    def test_amount_keeps_its_exact_value(self):
        self.assertEqual(amount(good(currency="BTC", amount="0.00000001")), Decimal("0.00000001"))
        self.assertEqual(amount(good(amount="999999999999999.99")), Decimal("999999999999999.99"))

    def test_memo_optional_and_empty_is_absent(self):
        self.assertIsNone(ok(good())["transfer"]["memo"])
        self.assertIsNone(ok(good(memo=""))["transfer"]["memo"])
        self.assertEqual(ok(good(memo="rent"))["transfer"]["memo"], "rent")
        self.assertEqual(ok(good(memo="x" * 140))["transfer"]["memo"], "x" * 140)

    def test_whole_amounts_and_zero_decimal_currency(self):
        self.assertEqual(amount(good(amount="5")), Decimal("5"))
        self.assertEqual(amount(good(currency="JPY", amount="1500")), Decimal("1500"))


class Amount(unittest.TestCase):
    def test_shapes_that_are_not_decimal_strings(self):
        bad = ["", " 1.00", "1.00 ", "-1.00", "+1.00", "1e3", "1E3", "1.", ".5", "1,00", "NaN", "Infinity", "inf", "1.0.0",
               "0x10", "１２", "1_000", "abc", "١٢"]
        for a in bad:
            self.assertIn("amount", errs(good(amount=a)), repr(a))

    def test_non_string_types(self):
        for a in (12.5, 12, True, None, ["1"], {"v": "1"}, {"$dec": "1"}):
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
        self.assertEqual(ok(good(source="x" * 64))["transfer"]["source"], "x" * 64)
        self.assertEqual(ok(good(source=" " + "x" * 64 + " "))["transfer"]["source"], "x" * 64)

    def test_same_account_is_an_error_on_dest_after_trimming(self):
        d = call("parse", payload=good(source="acc-1", dest=" acc-1 "))
        self.assertEqual(d["error_keys"], ["dest"])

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
        for p in (None, [], "x", 5, [{"$tuple": ["source", "a"]}]):
            self.assertEqual(call("parse", payload=p)["error_keys"], ["payload"], repr(p))

    def test_unknown_keys(self):
        e = errs(good(is_admin=True, note="x"))
        self.assertEqual(sorted(e), ["is_admin", "note"])

    def test_every_bad_field_is_reported_at_once(self):
        d = call("parse", payload={"source": "", "dest": "x" * 70, "currency": "ZZZ", "amount": "-1", "memo": 3, "extra": 1})
        self.assertEqual(sorted(d["errors"]), ["amount", "currency", "dest", "extra", "memo", "source"])
        self.assertTrue(d["all_messages_nonempty_str"])


if __name__ == "__main__":
    unittest.main()
