import unittest
from slug import slugify


class TestSlug(unittest.TestCase):
    # provenance: candidate
    # verifies: SL-1
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_runs_of_other_characters_collapse_to_one_dash(self):
        self.assertEqual(slugify("Hello,   World!! 2026"), "hello-world-2026")
    # provenance: candidate
    # verifies: SL-2
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_no_leading_or_trailing_dash(self):
        self.assertEqual(slugify("  --Hello--  "), "hello")
    # provenance: candidate
    # verifies: SL-3
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_idempotent(self):
        for t in ("Hello World", "  a  b  ", "A--B", "x_y.z", "???"):
            self.assertEqual(slugify(slugify(t)), slugify(t), t)
    # provenance: candidate
    # verifies: SL-4
    # author: reference@2026-12-11
    # ttl: 2026-12-30
    def test_no_alphanumerics_is_untitled(self):
        self.assertEqual(slugify("?!?"), "untitled")
