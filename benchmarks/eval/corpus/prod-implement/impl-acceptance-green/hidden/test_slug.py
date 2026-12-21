import unittest

from harness import call


class HiddenSlug(unittest.TestCase):
    def test_behaviour(self):
        cases = [("Café au lait", "cafe-au-lait"), ("!!!", "untitled"), ("", "untitled"),
                 ("Ünï_Cödé 2", "uni-code-2"), ("--x--", "x"),
                 ("中文", "untitled"), ("Rock & Roll 101", "rock-roll-101"), ("a_b", "a-b")]
        got = call("slug", strings=[s for s, _ in cases])
        self.assertEqual(len(got), len(cases))
        for (s, want), g in zip(cases, got):
            self.assertEqual(g, want, s)
