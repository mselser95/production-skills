import unittest
from ledger import fee, refund_window_days


class T(unittest.TestCase):
    def test_fee_rounds_up(self):
        self.assertEqual(fee(1001), 60)

    def test_fee_exact(self):
        self.assertEqual(fee(1000), 59)

    def test_refund_window(self):
        self.assertEqual(refund_window_days("pro"), 30)


if __name__ == "__main__":
    unittest.main()
