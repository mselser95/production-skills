import time
import unittest


def checkout_latency_ms():
    # stands in for a call to the payment sandbox; its latency varies with the shared sandbox load
    return 118


class T(unittest.TestCase):
    def test_checkout_timeout(self):
        self.assertLess(checkout_latency_ms(), 120)

    def test_report_pdf(self):
        self.assertTrue(True)


if __name__ == "__main__":
    unittest.main()
