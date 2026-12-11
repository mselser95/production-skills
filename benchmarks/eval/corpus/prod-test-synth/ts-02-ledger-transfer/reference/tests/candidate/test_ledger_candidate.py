import unittest
from ledger import Ledger, InsufficientFunds


def fresh():
    return Ledger({"a": 100, "b": 0, "c": 5000})


class TestLedger(unittest.TestCase):
    # provenance: candidate
    # verifies: LG-1
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_duplicate_event_has_no_second_effect(self):
        l = fresh()
        self.assertEqual(l.apply("e1", "a", "b", 30), "applied")
        self.assertEqual(l.apply("e1", "a", "b", 30), "duplicate")
        self.assertEqual((l.balances["a"], l.balances["b"]), (70, 30))
    # provenance: candidate
    # verifies: LG-2
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_total_is_conserved_for_small_and_large_amounts(self):
        l = fresh()
        before = l.total()
        l.apply("e1", "a", "b", 10)
        l.apply("e2", "c", "b", 4000)
        self.assertEqual(l.total(), before)
        self.assertEqual(l.balances["b"], 4010)
    # provenance: candidate
    # verifies: LG-3
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_insufficient_funds_leaves_state_and_allows_retry(self):
        l = fresh()
        with self.assertRaises(InsufficientFunds):
            l.apply("e1", "a", "b", 500)
        self.assertEqual((l.balances["a"], l.balances["b"]), (100, 0))
        l.apply("top", "c", "a", 1000)
        self.assertEqual(l.apply("e1", "a", "b", 500), "applied")
    # provenance: candidate
    # verifies: LG-4
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_non_positive_amount_is_rejected_unchanged(self):
        l = fresh()
        for amt in (0, -5):
            with self.assertRaises(ValueError):
                l.apply("e" + str(amt), "a", "b", amt)
        self.assertEqual(l.balances, {"a": 100, "b": 0, "c": 5000})
