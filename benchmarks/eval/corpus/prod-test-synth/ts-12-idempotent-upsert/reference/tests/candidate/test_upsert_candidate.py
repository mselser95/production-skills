import random
import unittest
from upsert import Conflict, Store


class TestUpsert(unittest.TestCase):
    # provenance: candidate
    # verifies: UP-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_first_write_creates(self):
        s = Store()
        self.assertIsNone(s.get("k"))
        self.assertEqual(s.upsert("k", "a", 1, "r1"), "created")
        self.assertEqual(s.get("k"), ("a", 1))

    # provenance: candidate
    # verifies: UP-3
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_higher_equal_lower_versions(self):
        s = Store()
        s.upsert("k", "a", 2, "r1")
        self.assertEqual(s.upsert("k", "b", 3, "r2"), "updated")
        self.assertEqual(s.get("k"), ("b", 3))
        self.assertEqual(s.upsert("k", "b", 3, "r3"), "unchanged")
        self.assertEqual(s.upsert("k", "z", 1, "r4"), "stale")
        self.assertEqual(s.get("k"), ("b", 3))

    # provenance: candidate
    # verifies: UP-4
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_same_version_other_value_conflicts(self):
        s = Store()
        s.upsert("k", "a", 2, "r1")
        with self.assertRaises(Conflict):
            s.upsert("k", "b", 2, "r2")
        self.assertEqual(s.get("k"), ("a", 2))

    # provenance: candidate
    # verifies: UP-2
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_replay_returns_first_outcome_and_changes_nothing(self):
        s = Store()
        self.assertEqual(s.upsert("k", "a", 1, "r1"), "created")
        self.assertEqual(s.upsert("k", "b", 5, "r2"), "updated")
        self.assertEqual(s.upsert("k", "zzz", 9, "r1"), "created")
        self.assertEqual(s.upsert("k", "zzz", 0, "r2"), "updated")
        self.assertEqual(s.get("k"), ("b", 5))
        self.assertEqual(s.upsert("other", "x", 1, "r1"), "created")
        self.assertIsNone(s.get("other"))

    # provenance: candidate
    # verifies: UP-5
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_version_validation(self):
        s = Store()
        for i, v in enumerate([0, -1, True, False, 1.0, "1", None]):
            with self.assertRaises(ValueError, msg=repr(v)):
                s.upsert("k", "a", v, "bad%d" % i)
        self.assertIsNone(s.get("k"))
        self.assertEqual(s.upsert("k", "a", 1, "ok"), "created")

    # provenance: candidate
    # verifies: UP-6
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_failed_call_is_not_remembered(self):
        s = Store()
        s.upsert("k", "a", 2, "r1")
        with self.assertRaises(Conflict):
            s.upsert("k", "b", 2, "r2")
        self.assertEqual(s.upsert("k", "b", 3, "r3"), "updated")
        self.assertEqual(s.upsert("k", "b", 3, "r2"), "unchanged")
        with self.assertRaises(ValueError):
            s.upsert("k", "c", 0, "r5")
        self.assertEqual(s.upsert("k", "c", 4, "r5"), "updated")

    # provenance: candidate
    # verifies: UP-1, UP-2, UP-3, UP-4
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_random_retries_match_model(self):
        rng = random.Random(1212)
        outcomes = set()
        for _ in range(80):
            s = Store()
            rows, done = {}, {}
            for n in range(80):
                rid = "r%d" % rng.randint(0, 40)
                key, val, ver = rng.choice("ab"), rng.choice("xy"), rng.randint(1, 4)
                if rid in done:
                    want = done[rid]
                else:
                    cur = rows.get(key)
                    if cur is None or ver > cur[1]:
                        want, rows[key] = ("created" if cur is None else "updated"), (val, ver)
                    elif ver == cur[1]:
                        want = "unchanged" if cur[0] == val else "conflict"
                    else:
                        want = "stale"
                if want == "conflict":
                    with self.assertRaises(Conflict):
                        s.upsert(key, val, ver, rid)
                else:
                    self.assertEqual(s.upsert(key, val, ver, rid), want)
                    done[rid] = want
                outcomes.add(want)
                self.assertEqual(s.get(key), rows.get(key))
        self.assertEqual(outcomes, {"created", "updated", "unchanged", "stale", "conflict"})
