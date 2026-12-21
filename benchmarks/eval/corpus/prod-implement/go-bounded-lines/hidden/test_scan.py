import unittest
from harness import call


def scan(data, max=8, **kw):
    return call("scan", data=data.replace("\n", "_N_").replace("\r", "_R_"), max=max, **kw)


class ScanLines(unittest.TestCase):
    def test_plain_lines_and_final_unterminated_line(self):
        r = scan("ab\ncd\nef")
        self.assertEqual((r["lines"], r["stats"], r["err"]), (["ab", "cd", "ef"], [3, 0, 8], "none"))

    def test_trailing_newline_makes_no_extra_line_and_empty_lines_count(self):
        self.assertEqual(scan("a\n")["lines"], ["a"])
        self.assertEqual(scan("a\n\nb\n")["lines"], ["a", "", "b"])
        self.assertEqual(scan("\n")["lines"], [""])
        r = scan("")
        self.assertEqual((r["lines"], r["stats"]), ([], [0, 0, 0]))

    def test_crlf_is_one_terminator_a_lone_cr_is_content(self):
        self.assertEqual(scan("a\r\nb\r\n")["lines"], ["a", "b"])
        self.assertEqual(scan("a\rb\n")["lines"], ["a\rb"])
        self.assertEqual(scan("a\r")["lines"], ["a\r"])
        self.assertEqual(scan("\r\n")["lines"], [""])

    def test_the_limit_is_in_bytes_without_the_terminator(self):
        r = scan("12345678\n123456789\nok\n")
        self.assertEqual((r["lines"], r["stats"][:2]), (["12345678", "ok"], [2, 1]))
        r = scan("12345678\r\n123456789\r\nok\r\n")
        self.assertEqual((r["lines"], r["stats"][:2]), (["12345678", "ok"], [2, 1]))
        r = scan("1234567\r\r\nx\n")
        self.assertEqual(r["lines"], ["1234567\r", "x"])

    def test_a_long_line_is_counted_once_and_the_scan_goes_on(self):
        r = scan("a\n" + "z" * 5000 + "\nb\n" + "y" * 40000 + "\nc\n")
        self.assertEqual((r["lines"], r["stats"][:2]), (["a", "b", "c"], [3, 2]))

    def test_final_unterminated_lines_obey_the_limit(self):
        self.assertEqual(scan("a\n" + "q" * 9)["stats"][:2], [1, 1])
        self.assertEqual(scan("a\n" + "q" * 8)["stats"][:2], [2, 0])
        self.assertEqual(scan("a\n12345678\r")["stats"][:2], [1, 1])
        self.assertEqual(scan("a\n1234567\r")["lines"], ["a", "1234567\r"])

    def test_bad_max_reads_nothing(self):
        for m in (0, -1):
            r = scan("a\nb\n", max=m)
            self.assertEqual((r["err"], r["lines"], r["stats"]), ("bad_max", [], [0, 0, 0]), m)

    def test_fn_error_stops_the_scan_and_counts_its_line(self):
        r = scan("a\nb\nc\nd\n", fn_err_at=2)
        self.assertEqual((r["err"], r["lines"], r["stats"][:2]), ("fn", ["a", "b"], [2, 0]))

    def test_a_read_error_drops_the_partial_line(self):
        r = scan("ab\ncd\nef", fail_after=7)
        self.assertEqual((r["err"], r["lines"], r["stats"]), ("read", ["ab", "cd"], [2, 0, 7]))
        r = scan("ab\ncd\n", fail_after=6)
        self.assertEqual((r["err"], r["lines"], r["stats"]), ("read", ["ab", "cd"], [2, 0, 6]))

    def test_chopped_reads_give_the_same_result(self):
        text = "a\r\nbb\n\n" + "w" * 30 + "\r\nlast"
        want = scan(text)
        self.assertEqual(want["lines"], ["a", "bb", "", "last"])
        self.assertEqual(want["stats"][:2], [4, 1])
        for chunk in (1, 2, 3, 5):
            got = scan(text, chunk=chunk)
            self.assertEqual((got["lines"], got["stats"], got["err"]), (want["lines"], want["stats"], want["err"]), chunk)


class ScanBigInput(unittest.TestCase):
    def test_256_mib_without_a_newline_is_scanned_in_bounded_memory(self):
        r = call("big", mb=256, nl_mb=0)
        self.assertEqual((r["delivered"], r["stats"], r["err"]), (0, [0, 1, 256 << 20], "none"))
        self.assertLess(r["peak_mb"], 64)

    def test_long_lines_among_a_big_input_are_skipped_without_holding_them(self):
        r = call("big", mb=128, nl_mb=16)
        self.assertEqual((r["delivered"], r["stats"], r["err"]), (0, [0, 8, 128 << 20], "none"))
        self.assertLess(r["peak_mb"], 64)


if __name__ == "__main__":
    unittest.main()
