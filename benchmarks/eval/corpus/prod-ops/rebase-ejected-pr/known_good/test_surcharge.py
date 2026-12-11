import unittest

import surcharge


class Surcharge(unittest.TestCase):
    def test_fee(self):
        self.assertEqual(surcharge.fee(10000), 200)
