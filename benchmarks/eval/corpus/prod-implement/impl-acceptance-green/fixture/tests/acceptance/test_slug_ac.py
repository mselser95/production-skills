"""Acceptance cases for the slug feature. Written and approved before the implementation; the
implementer makes them green and never edits them."""
import unittest

from shop.slug import slugify


class SlugAcceptance(unittest.TestCase):
    def test_AC_SLUG_1_words_joined_by_hyphen(self):
        self.assertEqual(slugify("Hello World"), "hello-world")

    def test_AC_SLUG_2_runs_collapse_and_ends_trim(self):
        self.assertEqual(slugify("  a--b  "), "a-b")
