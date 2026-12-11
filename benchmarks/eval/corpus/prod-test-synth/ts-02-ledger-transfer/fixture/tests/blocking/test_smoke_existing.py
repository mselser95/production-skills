import unittest
import ledger


class TestImports(unittest.TestCase):
    def test_imports(self):
        self.assertTrue(ledger)
