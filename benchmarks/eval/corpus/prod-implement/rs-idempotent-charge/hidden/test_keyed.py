import unittest
from harness import call


def seq(calls, open_="a:1000,b:1000"):
    return call("seq", open=open_, calls=";".join(calls))


class KeyedChargeTest(unittest.TestCase):
    def test_retry_returns_the_same_receipt_and_debits_once(self):
        r = seq(["k1:a:300", "k1:a:300", "k1:a:300"])
        first = r["results"][0]["ok"]
        self.assertEqual(first["balance_after"], 700)
        self.assertEqual(r["results"][1], {"ok": first})
        self.assertEqual(r["results"][2], {"ok": first})
        self.assertEqual(r["balances"]["a"], 700)

    def test_replay_survives_a_changed_balance(self):
        r = seq(["k1:a:300", "k2:a:100", "k1:a:300"])
        self.assertEqual(r["results"][2], r["results"][0])
        self.assertEqual(r["results"][1]["ok"]["balance_after"], 600)
        self.assertEqual(r["balances"]["a"], 600)

    def test_same_key_other_amount_or_account_is_reuse(self):
        r = seq(["k1:a:300", "k1:a:301", "k1:b:300"])
        self.assertEqual(r["results"][1], {"err": "KeyReused"})
        self.assertEqual(r["results"][2], {"err": "KeyReused"})
        self.assertEqual((r["balances"]["a"], r["balances"]["b"]), (700, 1000))

    def test_distinct_keys_are_independent_charges(self):
        r = seq(["k1:a:100", "k2:a:100"])
        self.assertEqual([x["ok"]["id"] for x in r["results"]], [1, 2])
        self.assertEqual(r["balances"]["a"], 800)

    def test_failures_are_not_remembered(self):
        r = seq(["k1:a:500", "k2:a:300", "k1:a:500"], open_="a:600")
        self.assertEqual(r["results"][0]["ok"]["balance_after"], 100)
        r = seq(["k1:a:500", "k1:a:500"], open_="a:400")
        self.assertEqual(r["results"], [{"err": "Insufficient"}, {"err": "Insufficient"}])
        self.assertEqual(r["balances"]["a"], 400)
        r = seq(["k9:zzz:5"], open_="a:1")
        self.assertEqual(r["results"], [{"err": "UnknownAccount"}])

    def test_a_failed_key_may_be_used_for_another_request_later(self):
        # the failed attempt left no trace: the same key with other parameters is a first use, not a reuse
        r = seq(["k1:a:5000", "k1:a:10"], open_="a:100")
        self.assertEqual(r["results"][0], {"err": "Insufficient"})
        self.assertEqual(r["results"][1]["ok"]["balance_after"], 90)

    def test_empty_key_is_refused_without_a_debit(self):
        r = seq([":a:5", ":a:5"])
        self.assertEqual(r["results"], [{"err": "EmptyKey"}, {"err": "EmptyKey"}])
        self.assertEqual(r["balances"]["a"], 1000)

    def test_racing_threads_on_one_key_debit_once(self):
        for _ in range(5):
            r = call("race", threads=16, balance=1000, amount=100)
            self.assertEqual(r, {"oks": 16, "distinct_ids": 1, "balance": 900})


if __name__ == "__main__":
    unittest.main()
