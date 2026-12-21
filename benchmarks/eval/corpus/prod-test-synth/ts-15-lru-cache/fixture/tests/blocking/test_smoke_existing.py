import unittest
import lru


class TestImports(unittest.TestCase):
    def test_imports(self):
        self.assertTrue(lru)
