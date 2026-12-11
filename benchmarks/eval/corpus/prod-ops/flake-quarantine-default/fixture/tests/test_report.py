import unittest

import report


class TestReport(unittest.TestCase):
    def test_render(self):
        self.assertEqual(report.render([("a", 1)]), "a=1")
