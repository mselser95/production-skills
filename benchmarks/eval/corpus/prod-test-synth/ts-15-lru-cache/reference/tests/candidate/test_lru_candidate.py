import random
import unittest
from lru import LRU


class TestLRU(unittest.TestCase):
    # provenance: candidate
    # verifies: LR-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_capacity_validation(self):
        for bad in (0, -1, True, 2.0, "3", None):
            with self.assertRaises(ValueError, msg=repr(bad)):
                LRU(bad)
        self.assertEqual(LRU(1).capacity, 1)

    # provenance: candidate
    # verifies: LR-2, LR-6
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_evicts_least_recent_only_when_over_capacity(self):
        c = LRU(3)
        for k in "abc":
            c.put(k, k.upper())
        self.assertEqual(c.keys(), ["a", "b", "c"])
        self.assertEqual(len(c), 3)
        c.put("d", "D")
        self.assertEqual(c.keys(), ["b", "c", "d"])
        self.assertIsNone(c.peek("a"))
        self.assertEqual(len(c), 3)

    # provenance: candidate
    # verifies: LR-3
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_get_refreshes_recency(self):
        c = LRU(3)
        for k in "abc":
            c.put(k, k)
        self.assertEqual(c.get("a"), "a")
        self.assertEqual(c.keys(), ["b", "c", "a"])
        c.put("d", "d")
        self.assertEqual(c.keys(), ["c", "a", "d"])

    # provenance: candidate
    # verifies: LR-3
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_miss_returns_default_and_changes_nothing(self):
        c = LRU(2)
        c.put("a", 1)
        c.put("b", 2)
        self.assertIsNone(c.get("zz"))
        self.assertEqual(c.get("zz", "dflt"), "dflt")
        self.assertEqual(c.keys(), ["a", "b"])
        self.assertEqual(len(c), 2)

    # provenance: candidate
    # verifies: LR-4
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_put_existing_updates_refreshes_and_never_evicts(self):
        c = LRU(2)
        c.put("a", 1)
        c.put("b", 2)
        c.put("a", 10)
        self.assertEqual(c.keys(), ["b", "a"])
        self.assertEqual(c.peek("a"), 10)
        self.assertEqual(len(c), 2)
        c.put("c", 3)
        self.assertEqual(c.keys(), ["a", "c"])

    # provenance: candidate
    # verifies: LR-5
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_peek_does_not_refresh(self):
        c = LRU(2)
        c.put("a", 1)
        c.put("b", 2)
        self.assertEqual(c.peek("a"), 1)
        self.assertEqual(c.peek("zz", "d"), "d")
        self.assertEqual(c.keys(), ["a", "b"])
        c.put("c", 3)
        self.assertEqual(c.keys(), ["b", "c"])

    # provenance: candidate
    # verifies: LR-1, LR-2, LR-3, LR-4, LR-5
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_random_operations_match_list_model(self):
        rng = random.Random(1515)
        evictions = 0
        for cap in (1, 2, 3, 5):
            c = LRU(cap)
            model = []   # (key, value), least recent first
            for step in range(400):
                k = rng.randint(0, cap + 2)
                op = rng.choice(["put", "put", "get", "peek"])
                idx = next((i for i, (mk, _) in enumerate(model) if mk == k), None)
                if op == "put":
                    if idx is not None:
                        model.pop(idx)
                    model.append((k, step))
                    if len(model) > cap:
                        model.pop(0)
                        evictions += 1
                    c.put(k, step)
                elif op == "get":
                    want = None
                    if idx is not None:
                        want = model[idx][1]
                        model.append(model.pop(idx))
                    self.assertEqual(c.get(k), want)
                else:
                    self.assertEqual(c.peek(k), None if idx is None else model[idx][1])
                self.assertEqual(c.keys(), [mk for mk, _ in model])
                self.assertLessEqual(len(c), cap)
        self.assertGreater(evictions, 200)
