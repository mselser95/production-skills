import unittest

from shop.orderline import LineRejected, parse_order_line


class Rec:
    def __init__(self):
        self.calls = []

    def inc(self, name, **labels):
        self.calls.append((name, labels))


class OrderLineTest(unittest.TestCase):
    # provenance: candidate
    # verifies: -
    # author: prod-implement@2026-12-11
    # ttl: 2026-12-31
    # pinning: true
    def test_accepts_and_counts_nothing(self):
        m = Rec()
        self.assertEqual(parse_order_line("AB-1,12", m), ("AB-1", 12))
        self.assertEqual(m.calls, [])

    # provenance: candidate
    # verifies: -
    # author: prod-implement@2026-12-11
    # ttl: 2026-12-31
    def test_bad_format_is_raised_and_counted(self):
        m = Rec()
        with self.assertRaises(LineRejected) as cm:
            parse_order_line("AB-1", m)
        self.assertEqual(cm.exception.reason, "bad_format")
        self.assertEqual(m.calls, [("orderline.rejected", {"reason": "bad_format"})])

    # provenance: candidate
    # verifies: -
    # author: prod-implement@2026-12-11
    # ttl: 2026-12-31
    def test_out_of_range_is_raised_and_counted(self):
        m = Rec()
        with self.assertRaises(LineRejected) as cm:
            parse_order_line("AB-1,1000", m)
        self.assertEqual(cm.exception.reason, "out_of_range")
        self.assertEqual(m.calls, [("orderline.rejected", {"reason": "out_of_range"})])


if __name__ == "__main__":
    unittest.main()
