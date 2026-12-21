import unittest

from harness import call


def parse(lines):
    got = call("parse", lines=lines)
    assert len(got) == len(lines)
    return got


class HiddenOrderLine(unittest.TestCase):
    def test_accepts_without_metrics(self):
        g = parse(["AB-1,12"])[0]
        self.assertEqual(g.get("ret"), ["AB-1", 12])
        self.assertEqual(g["calls"], [])

    def test_bad_format(self):
        lines = ["", "AB-1", "AB-1,1,2", "AB-1,x", "AB-1,1.5", "AB-1,-3", "AB-1,"]
        for line, g in zip(lines, parse(lines)):
            self.assertEqual(g.get("exc"), "LineRejected", line)
            self.assertEqual(g["reason"], "bad_format", line)
            self.assertEqual(g["calls"], [["orderline.rejected", [["reason", "bad_format"]]]], line)

    def test_out_of_range(self):
        lines = ["AB-1,0", "AB-1,1000"]
        for line, g in zip(lines, parse(lines)):
            self.assertEqual(g.get("exc"), "LineRejected", line)
            self.assertEqual(g["reason"], "out_of_range", line)
            self.assertEqual(g["calls"], [["orderline.rejected", [["reason", "out_of_range"]]]], line)
