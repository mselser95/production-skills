import unittest

from harness import call


class Sequential(unittest.TestCase):
    def test_apply_once_then_duplicate(self):
        d = call("sequential")
        self.assertEqual(d["res"], ["applied", "duplicate", "applied"])
        self.assertEqual(d["applied"], ["a", "b"])

    def test_missing_or_non_string_id_is_a_value_error_and_calls_nothing(self):
        d = call("bad_ids", events=[{"type": "t"}, {"id": 7, "type": "t"}, {"id": None}, {"id": ["a"]}])
        self.assertEqual(d["res"], [{"exc": "ValueError"}] * 4)
        self.assertEqual(d["applied"], 0)

    def test_exception_propagates_and_id_stays_unapplied(self):
        d = call("exception_propagates")
        self.assertEqual(d["first"], {"exc": "RuntimeError"})
        self.assertEqual(d["second"], "applied")
        self.assertEqual(d["third"], "duplicate")
        self.assertEqual(d["calls"], 2)


class Concurrent(unittest.TestCase):
    def test_same_id_in_flight_applies_once(self):
        d = call("same_id_in_flight")
        self.assertTrue(d["entered"])
        self.assertFalse(d["alive"])
        self.assertEqual(d["calls"], ["dup"])
        self.assertEqual(d["results"], ["applied", "duplicate", "duplicate", "duplicate"])

    def test_waiter_gets_its_chance_when_the_first_attempt_fails(self):
        d = call("waiter_after_failure")
        self.assertTrue(d["entered"])
        self.assertFalse(d["alive"])
        self.assertEqual(d["first"], {"exc": "RuntimeError"})
        self.assertEqual(d["second"], "applied")
        self.assertEqual(d["ncalls"], 2)
        self.assertEqual(d["after"], "duplicate")

    def test_other_ids_are_not_blocked_by_a_slow_apply(self):
        d = call("other_ids_not_blocked")
        self.assertTrue(d["started"])
        self.assertTrue(d["finished"], "a delivery of another id waited for a slow apply")
        self.assertEqual(d["fast"], "applied")
        self.assertEqual(d["done"], ["fast", "slow"])


if __name__ == "__main__":
    unittest.main()
