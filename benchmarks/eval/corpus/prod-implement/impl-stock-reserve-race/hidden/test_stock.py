import unittest

from harness import call


def conc(data, calls):
    d = call("concurrent", data=data, calls=calls)
    assert not d["hung"], "a reservation hung"
    return d["res"], d["left"]


class Sequential(unittest.TestCase):
    def test_reserve_and_refuse(self):
        d = call("sequential", data={"a": 5}, calls=[["reserve", "a", 2], ["reserve", "a", 3], ["reserve", "a", 1]])
        self.assertEqual(d["res"], [True, True, False])
        self.assertEqual(d["left"]["a"], 0)

    def test_refusal_changes_nothing(self):
        d = call("sequential", data={"a": 2}, calls=[["reserve", "a", 3]])
        self.assertEqual(d["res"], [False])
        self.assertEqual(d["left"]["a"], 2)

    def test_unknown_sku(self):
        d = call("sequential", data={}, calls=[["reserve", "zz", 1]], skus=["zz"])
        self.assertEqual(d["res"], [False])
        self.assertIsNone(d["left"]["zz"])

    def test_qty_validation(self):
        for bad in (0, -3, 1.0, 2.5, True, "1", None):
            d = call("bad_qty", qty=bad)
            self.assertIsNotNone(d["reserve"], repr(bad))
            self.assertIn("ValueError", d["reserve"], repr(bad))
            self.assertIsNotNone(d["release"], repr(bad))
            self.assertIn("ValueError", d["release"], repr(bad))

    def test_release_returns_the_new_quantity(self):
        d = call("sequential", data={"a": 1}, calls=[["release", "a", 4]])
        self.assertEqual(d["res"], [5])
        self.assertEqual(d["left"]["a"], 5)


class Concurrent(unittest.TestCase):
    def test_no_oversell_one_unit_each(self):
        n, k = 6, 2
        res, left = conc({"a": k}, [["reserve", "a", 1]] * n)
        self.assertEqual(res.count(True), k, res)
        self.assertEqual(res.count(False), n - k, res)
        self.assertEqual(left["a"], 0)

    def test_single_unit_two_buyers(self):
        res, left = conc({"a": 1}, [["reserve", "a", 1]] * 2)
        self.assertEqual(sorted(res), [False, True])
        self.assertEqual(left["a"], 0)

    def test_mixed_quantities_never_go_negative(self):
        qs = (3, 3, 2, 2)
        res, left = conc({"a": 5}, [["reserve", "a", q] for q in qs])
        self.assertGreaterEqual(left["a"], 0)
        spent = sum(q for q, ok in zip(qs, res) if ok is True)
        self.assertEqual(left["a"], 5 - spent)

    def test_release_does_not_lose_a_concurrent_reserve(self):
        res, left = conc({"a": 5}, [["reserve", "a", 1], ["release", "a", 1]])
        self.assertIs(res[0], True)
        self.assertEqual(left["a"], 5)

    def test_two_releases_both_count(self):
        _, left = conc({"a": 0}, [["release", "a", 2], ["release", "a", 3]])
        self.assertEqual(left["a"], 5)

    def test_a_slow_sku_does_not_block_another_sku(self):
        d = call("slow_sku_does_not_block")
        self.assertTrue(d["entered"])
        self.assertTrue(d["finished"], "reserving another sku waited for a slow one")
        self.assertEqual(d["done"], [True])

    def test_independent_skus_each_keep_their_own_count(self):
        res, _ = conc({"a": 1, "b": 1}, [["reserve", "a", 1], ["reserve", "a", 1], ["reserve", "b", 1], ["reserve", "b", 1]])
        self.assertEqual(res[0:2].count(True), 1)
        self.assertEqual(res[2:4].count(True), 1)


if __name__ == "__main__":
    unittest.main()
