import unittest

import calc


class Calc(unittest.TestCase):
    def test_bulk(self):
        self.assertEqual(calc.bulk_total([1, 2, 3]), 6)

    def test_clamp(self):
        self.assertEqual(calc.clamp(15, 0, 10), 10)


if __name__ == "__main__":
    unittest.main()
