import unittest

import app
import reports


class AppTest(unittest.TestCase):
    def test_checkout(self):
        self.assertEqual(app.checkout_total(1050), 1134)

    def test_invoice(self):
        self.assertEqual(app.invoice_total(1050, 300), 1434)

    def test_banner_off(self):
        self.assertEqual(app.banner(), "")


class ReportsTest(unittest.TestCase):
    def test_quarterly(self):
        self.assertEqual(reports.quarterly([500, 550]), 1134)


if __name__ == "__main__":
    unittest.main()
