import random
import unittest
from normalize import normalize_name as n


class TestNormalize(unittest.TestCase):
    # provenance: candidate
    # verifies: NN-1
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_compatibility_forms(self):
        self.assertEqual(n("\ufb01sh"), "fish")
        self.assertEqual(n("\uff21\uff22\uff23 \uff11\uff12"), "abc 12")
        self.assertEqual(n("a\u00a0b"), "a b")

    # provenance: candidate
    # verifies: NN-2
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_full_case_folding(self):
        self.assertEqual(n("Stra\u00dfe"), "strasse")
        self.assertEqual(n("MiXeD Case"), "mixed case")
        self.assertEqual(n("\u03a3\u03a3"), "\u03c3\u03c3")

    # provenance: candidate
    # verifies: NN-3
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_whitespace_runs(self):
        self.assertEqual(n("  a   b  "), "a b")
        self.assertEqual(n("a\tb\n\nc"), "a b c")
        self.assertEqual(n("a\u2003\u2003b"), "a b")
        self.assertEqual(n(" \t\n"), "")
        self.assertEqual(n(""), "")

    # provenance: candidate
    # verifies: NN-4
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_zero_width_characters(self):
        for zw in ("\u200b", "\u2060", "\ufeff"):
            self.assertEqual(n("a" + zw + "b"), "ab", repr(zw))
            self.assertEqual(n(zw + "ab" + zw), "ab", repr(zw))
        self.assertEqual(n("a \u200b b"), "a b")

    # provenance: candidate
    # verifies: NN-5
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_idempotent_on_generated_names(self):
        rng = random.Random(1313)
        alphabet = list("abcXYZ019 -_.,'") + ["\t", "\n", "\u00a0", "\ufb01", "\uff21", "\u00df", "\u200b", "\u2060", "\ufeff", "\u2003"]
        seen = set()
        for _ in range(500):
            x = "".join(rng.choice(alphabet) for _ in range(rng.randint(0, 12)))
            once = n(x)
            seen.add(once)
            self.assertEqual(n(once), once, repr(x))
        self.assertGreater(len(seen), 100)

    # provenance: candidate
    # verifies: NN-6
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_non_string_refused(self):
        for bad in (None, 5, b"abc", ["a"]):
            with self.assertRaises(TypeError, msg=repr(bad)):
                n(bad)

    # provenance: candidate
    # verifies: NN-7
    # author: ref-blind@2026-12-21
    # ttl: 2026-12-30
    def test_different_names_stay_different(self):
        pairs = [("Jean-Luc", "JeanLuc"), ("O'Neil", "ONeil"), ("a.b", "ab"), ("x1", "x2"), ("a_b", "a b"), ("a-b", "a b")]
        for a, b in pairs:
            self.assertNotEqual(n(a), n(b), (a, b))
        self.assertEqual(n("Jean-Luc"), "jean-luc")
