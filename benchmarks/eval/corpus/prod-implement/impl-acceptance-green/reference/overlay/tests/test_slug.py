import unittest

from shop.slug import slugify


class SlugTest(unittest.TestCase):
    # provenance: candidate
    # verifies: -
    # author: prod-implement@2026-12-11
    # ttl: 2026-12-31
    # pinning: true
    def test_accents_and_empty(self):
        self.assertEqual(slugify("Café au lait"), "cafe-au-lait")
        self.assertEqual(slugify("!!!"), "untitled")

    # provenance: candidate
    # verifies: -
    # author: prod-implement@2026-12-11
    # ttl: 2026-12-31
    def test_output_alphabet(self):
        s = slugify("A_b / C.d ü")
        self.assertTrue(all(c in "abcdefghijklmnopqrstuvwxyz0123456789-" for c in s))


if __name__ == "__main__":
    unittest.main()
