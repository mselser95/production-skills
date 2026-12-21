import unittest
from harness import call

E = "é"          # e + combining acute (3 bytes)
FLAG = "❤️"  # heart + variation selector (3 + 3 bytes)


def b(s, n):
    return call("bytes", s=s, max=n)


def e(s, n):
    return call("ell", s=s, max=n)


class TruncateBytes(unittest.TestCase):
    def test_fits_is_returned_whole(self):
        for s in ["", "abc", "héllo", E + "x", "日本語"]:
            self.assertEqual(b(s, len(s.encode())), s)
            self.assertEqual(b(s, len(s.encode()) + 10), s)

    def test_ascii(self):
        self.assertEqual(b("hello world", 5), "hello")
        self.assertEqual(b("hello", 0), "")

    def test_never_splits_a_char(self):
        self.assertEqual(b("héllo", 1), "h")
        self.assertEqual(b("héllo", 2), "h")
        self.assertEqual(b("héllo", 3), "hé")
        self.assertEqual(b("日本語", 8), "日本")
        self.assertEqual(b("日本語", 2), "")
        self.assertEqual(b("a\U0001F600b", 4), "a")
        self.assertEqual(b("a\U0001F600b", 5), "a\U0001F600")

    def test_never_splits_a_cluster(self):
        self.assertEqual(b("a" + E + "b", 1), "a")
        self.assertEqual(b("a" + E + "b", 2), "a")
        self.assertEqual(b("a" + E + "b", 3), "a")
        self.assertEqual(b("a" + E + "b", 4), "a" + E)
        self.assertEqual(b("a" + E + "b", 5), "a" + E + "b")
        self.assertEqual(b(E + "x", 2), "")
        self.assertEqual(b(FLAG + "x", 5), "")
        self.assertEqual(b(FLAG + "x", 6), FLAG)

    def test_several_marks_in_one_cluster(self):
        s = "ö́q"   # o + two marks (1 + 2 + 2 bytes) + q
        self.assertEqual(b(s, 2), "")
        self.assertEqual(b(s, 4), "")
        self.assertEqual(b(s, 5), "ö́")

    def test_leading_marks_form_their_own_cluster(self):
        s = "́́ab"    # two marks (4 bytes) then a, b
        self.assertEqual(b(s, 2), "")
        self.assertEqual(b(s, 3), "")
        self.assertEqual(b(s, 4), "́́")
        self.assertEqual(b(s, 5), "́́a")

    def test_a_mark_range_edge(self):
        self.assertEqual(b("a\u036fb", 2), "")       # U+036F is a mark: a + mark is one 3-byte cluster
        self.assertEqual(b("a\u036fb", 3), "a\u036f")
        self.assertEqual(b("a\u0370b", 2), "a")      # U+0370 is a letter (2 bytes), not a mark
        self.assertEqual(b("a\u0370b", 3), "a\u0370")


class TruncateEllipsis(unittest.TestCase):
    def test_fits_is_unchanged(self):
        self.assertEqual(e("hello", 5), "hello")
        self.assertEqual(e("", 0), "")
        self.assertEqual(e("héllo", 6), "héllo")

    def test_cut_ascii_includes_the_ellipsis_in_the_budget(self):
        self.assertEqual(e("hello world", 8), "hello…")
        self.assertEqual(e("hello world", 4), "h…")
        self.assertEqual(e("hello world", 3), "…")

    def test_too_small_for_the_ellipsis_is_empty(self):
        for n in (0, 1, 2):
            self.assertEqual(e("hello", n), "", n)

    def test_whole_clusters_only(self):
        self.assertEqual(e("日本語日本語", 10), "日本…")
        self.assertEqual(e("日本語日本語", 9), "日本\u2026")
        self.assertEqual(e("日本語日本語", 8), "日\u2026")
        self.assertEqual(e("a" + E + "bcde", 7), "a" + E + "\u2026")
        self.assertEqual(e("a" + E + "bcde", 6), "a\u2026")
        self.assertEqual(e("a" + E + "bcde", 8), "a" + E + "bcde")

    def test_result_never_exceeds_the_budget(self):
        for s in ["héllo wörld", "日本語日本語日本語", "a" + E + "b" + E + "c" + E, "x\U0001F600" * 6]:
            for n in range(0, len(s.encode()) + 2):
                r = e(s, n)
                self.assertLessEqual(len(r.encode()), n, (s, n))


class TruncateString(unittest.TestCase):
    def test_truncate_matches_truncate_bytes_and_never_panics(self):
        for s in ["héllo", "日本語", "a" + E + "b", "a\U0001F600b", FLAG + "x", ""]:
            for n in range(0, len(s.encode()) + 2):
                self.assertEqual(call("trunc", s=s, max=n), b(s, n), (s, n))


if __name__ == "__main__":
    unittest.main()
