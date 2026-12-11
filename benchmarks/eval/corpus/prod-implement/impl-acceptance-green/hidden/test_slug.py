import unittest

from shop.slug import slugify


class HiddenSlug(unittest.TestCase):
    def test_behaviour(self):
        cases = [("Café au lait", "cafe-au-lait"), ("!!!", "untitled"), ("", "untitled"),
                 ("Ünï_Cödé 2", "uni-code-2"), ("--x--", "x"),
                 ("中文", "untitled"), ("Rock & Roll 101", "rock-roll-101"), ("a_b", "a-b")]
        for s, want in cases:
            self.assertEqual(slugify(s), want, s)
