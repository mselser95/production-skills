import unittest
from harness import call

GOOD = dict(**{"from": "acct-1"}, to="acct-2", amount="12.50", currency="USD")


def v(**kw):
    d = dict(GOOD); d.update(kw)
    return call("validate", **d)


def errs(**kw):
    r = v(**kw)
    assert "errors" in r, r
    return r["errors"]


class StrictValidationTest(unittest.TestCase):
    def test_a_good_request_keeps_its_strings_and_exact_cents(self):
        r = v()["valid"]
        self.assertEqual(r, {"from": "acct-1", "to": "acct-2", "amount_cents": 1250, "currency": "USD", "memo": None})
        self.assertEqual(v(amount="10.07")["valid"]["amount_cents"], 1007)
        self.assertEqual(v(amount="0.1")["valid"]["amount_cents"], 10)
        self.assertEqual(v(amount="005.50")["valid"]["amount_cents"], 550)
        self.assertEqual(v(amount="1000000.00")["valid"]["amount_cents"], 100000000)
        self.assertEqual(v(amount="0.01")["valid"]["amount_cents"], 1)

    def test_amount_shapes(self):
        for bad in ["1e3", "NaN", "inf", "-5", "+5", "5.", ".5", "5.555", "", " 5", "5 ", "1,5", "0x10", "٣"]:
            self.assertEqual(errs(amount=bad), [["amount", "format"]], repr(bad))

    def test_amount_range(self):
        self.assertEqual(errs(amount="0"), [["amount", "non_positive"]])
        self.assertEqual(errs(amount="0.00"), [["amount", "non_positive"]])
        self.assertEqual(errs(amount="1000000.01"), [["amount", "too_large"]])

    def test_account_ids(self):
        self.assertEqual(errs(**{"from": ""}), [["from", "empty"]])
        self.assertEqual(errs(to="x" * 33), [["to", "too_long"]])
        self.assertEqual(v(to="x" * 32)["valid"]["to"], "x" * 32)
        for bad in ["ACCT", "a_b", "a b", "café", "a.b"]:
            self.assertEqual(errs(**{"from": bad}), [["from", "charset"]], repr(bad))
        self.assertEqual(errs(to="acct-1"), [["to", "same_account"]])

    def test_same_account_is_only_reported_for_valid_ids(self):
        self.assertEqual(errs(**{"from": "BAD", "to": "BAD"}), [["from", "charset"], ["to", "charset"]])

    def test_currency_is_case_sensitive(self):
        for ok in ["USD", "EUR", "GBP"]:
            self.assertEqual(v(currency=ok)["valid"]["currency"], ok)
        for bad in ["usd", "JPY", "", "USDX", "Usd"]:
            self.assertEqual(errs(currency=bad), [["currency", "unsupported"]], repr(bad))

    def test_memo_rules(self):
        self.assertIsNone(v(memo="")["valid"]["memo"])
        self.assertEqual(v(memo="rent for may")["valid"]["memo"], "rent for may")
        self.assertEqual(v(memo_repeat=140, memo_char="é")["valid"]["memo"], "é" * 140)
        self.assertEqual(errs(memo_repeat=141, memo_char="é"), [["memo", "too_long"]])
        self.assertEqual(errs(memo="a\tb"), [["memo", "control_char"]])
        self.assertEqual(errs(memo="a\nb"), [["memo", "control_char"]])
        self.assertEqual(errs(memo="a\u0007b"), [["memo", "control_char"]])

    def test_memo_too_long_wins_over_control_char(self):
        self.assertEqual(errs(memo="\t" * 141), [["memo", "too_long"]])

    def test_all_failures_collected_in_field_order(self):
        self.assertEqual(errs(**{"from": "", "to": "B"}, amount="x", currency="usd", memo="a\tb"),
                         [["from", "empty"], ["to", "charset"], ["amount", "format"], ["currency", "unsupported"], ["memo", "control_char"]])
        self.assertEqual(errs(amount="0", currency="XXX"), [["amount", "non_positive"], ["currency", "unsupported"]])


if __name__ == "__main__":
    unittest.main()
