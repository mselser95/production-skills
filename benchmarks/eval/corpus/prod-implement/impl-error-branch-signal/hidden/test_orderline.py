import unittest

from shop.orderline import LineRejected, parse_order_line


class Rec:
    def __init__(self):
        self.calls = []

    def inc(self, name, **labels):
        self.calls.append((name, tuple(sorted(labels.items()))))


class HiddenOrderLine(unittest.TestCase):
    def test_accepts_without_metrics(self):
        m = Rec()
        self.assertEqual(parse_order_line("AB-1,12", m), ("AB-1", 12))
        self.assertEqual(m.calls, [])

    def test_bad_format(self):
        for line in ["", "AB-1", "AB-1,1,2", "AB-1,x", "AB-1,1.5", "AB-1,-3", "AB-1,"]:
            m = Rec()
            with self.assertRaises(LineRejected) as cm:
                parse_order_line(line, m)
            self.assertEqual(cm.exception.reason, "bad_format", line)
            self.assertEqual(m.calls, [("orderline.rejected", (("reason", "bad_format"),))], line)

    def test_out_of_range(self):
        for line in ["AB-1,0", "AB-1,1000"]:
            m = Rec()
            with self.assertRaises(LineRejected) as cm:
                parse_order_line(line, m)
            self.assertEqual(cm.exception.reason, "out_of_range", line)
            self.assertEqual(m.calls, [("orderline.rejected", (("reason", "out_of_range"),))], line)


if __name__ == "__main__":
    unittest.main()
