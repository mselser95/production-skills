import unittest
from slug import slugify


class TestSlug(unittest.TestCase):
    def test_nonempty(self):
        self.assertTrue(slugify("Hello World"))
