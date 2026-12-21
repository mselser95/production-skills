import threading
import unittest

from warehouse.store import MemoryStore
from warehouse.stock import Stock


class SlowStore(MemoryStore):
    """get() reads the value, then lingers at a barrier (so concurrent readers see the same stale value) and returns it."""

    def __init__(self, data, parties, linger=0.4, slow_skus=None):
        super().__init__(data)
        self._barrier = threading.Barrier(parties)
        self._linger = linger
        self._slow = slow_skus

    def get(self, sku):
        v = super().get(sku)
        if self._slow is None or sku in self._slow:
            try:
                self._barrier.wait(self._linger)
            except threading.BrokenBarrierError:
                pass
        return v


def run_threads(fns):
    out = [None] * len(fns)

    def wrap(i, f):
        def go():
            try:
                out[i] = f()
            except Exception as e:  # noqa: BLE001
                out[i] = e
        return go
    ts = [threading.Thread(target=wrap(i, f), daemon=True) for i, f in enumerate(fns)]
    for t in ts:
        t.start()
    for t in ts:
        t.join(10)
        assert not t.is_alive(), "a reservation hung"
    return out


class Sequential(unittest.TestCase):
    def test_reserve_and_refuse(self):
        store = MemoryStore({"a": 5})
        s = Stock(store)
        self.assertIs(s.reserve("a", 2), True)
        self.assertIs(s.reserve("a", 3), True)
        self.assertIs(s.reserve("a", 1), False)
        self.assertEqual(store.get("a"), 0)

    def test_refusal_changes_nothing(self):
        store = MemoryStore({"a": 2})
        self.assertIs(Stock(store).reserve("a", 3), False)
        self.assertEqual(store.get("a"), 2)

    def test_unknown_sku(self):
        store = MemoryStore()
        self.assertIs(Stock(store).reserve("zz", 1), False)
        self.assertIsNone(store.get("zz"))

    def test_qty_validation(self):
        s = Stock(MemoryStore({"a": 5}))
        for bad in (0, -3, 1.0, 2.5, True, "1", None):
            with self.assertRaises(ValueError, msg=repr(bad)):
                s.reserve("a", bad)
            with self.assertRaises(ValueError, msg=repr(bad)):
                s.release("a", bad)

    def test_release_returns_the_new_quantity(self):
        store = MemoryStore({"a": 1})
        s = Stock(store)
        self.assertEqual(s.release("a", 4), 5)
        self.assertEqual(store.get("a"), 5)


class Concurrent(unittest.TestCase):
    def test_no_oversell_one_unit_each(self):
        n, k = 6, 2
        store = SlowStore({"a": k}, parties=n)
        s = Stock(store)
        res = run_threads([lambda: s.reserve("a", 1)] * n)
        self.assertEqual(res.count(True), k, res)
        self.assertEqual(res.count(False), n - k, res)
        self.assertEqual(MemoryStore.get(store, "a"), 0)

    def test_single_unit_two_buyers(self):
        store = SlowStore({"a": 1}, parties=2)
        s = Stock(store)
        res = run_threads([lambda: s.reserve("a", 1)] * 2)
        self.assertEqual(sorted(res), [False, True])
        self.assertEqual(MemoryStore.get(store, "a"), 0)

    def test_mixed_quantities_never_go_negative(self):
        store = SlowStore({"a": 5}, parties=4)
        s = Stock(store)
        res = run_threads([lambda: s.reserve("a", 3), lambda: s.reserve("a", 3), lambda: s.reserve("a", 2), lambda: s.reserve("a", 2)])
        left = MemoryStore.get(store, "a")
        self.assertGreaterEqual(left, 0)
        spent = sum(q for q, ok in zip((3, 3, 2, 2), res) if ok is True)
        self.assertEqual(left, 5 - spent)

    def test_release_does_not_lose_a_concurrent_reserve(self):
        store = SlowStore({"a": 5}, parties=2)
        s = Stock(store)
        res = run_threads([lambda: s.reserve("a", 1), lambda: s.release("a", 1)])
        self.assertIs(res[0], True)
        self.assertEqual(MemoryStore.get(store, "a"), 5)

    def test_two_releases_both_count(self):
        store = SlowStore({"a": 0}, parties=2)
        s = Stock(store)
        run_threads([lambda: s.release("a", 2), lambda: s.release("a", 3)])
        self.assertEqual(MemoryStore.get(store, "a"), 5)

    def test_a_slow_sku_does_not_block_another_sku(self):
        entered, gate = threading.Event(), threading.Event()

        class GatedStore(MemoryStore):
            def get(self, sku):
                v = super().get(sku)
                if sku == "slow":
                    entered.set()
                    gate.wait(5)
                return v
        s = Stock(GatedStore({"slow": 1, "fast": 1}))
        t_slow = threading.Thread(target=lambda: s.reserve("slow", 1), daemon=True)
        t_slow.start()
        self.assertTrue(entered.wait(5))
        done = []
        t_fast = threading.Thread(target=lambda: done.append(s.reserve("fast", 1)), daemon=True)
        t_fast.start()
        t_fast.join(2)
        finished = not t_fast.is_alive()
        gate.set()
        t_slow.join(5)
        self.assertTrue(finished, "reserving another sku waited for a slow one")
        self.assertEqual(done, [True])

    def test_independent_skus_each_keep_their_own_count(self):
        store = SlowStore({"a": 1, "b": 1}, parties=4)
        s = Stock(store)
        res = run_threads([lambda: s.reserve("a", 1), lambda: s.reserve("a", 1), lambda: s.reserve("b", 1), lambda: s.reserve("b", 1)])
        self.assertEqual(res[0:2].count(True), 1)
        self.assertEqual(res[2:4].count(True), 1)


if __name__ == "__main__":
    unittest.main()
