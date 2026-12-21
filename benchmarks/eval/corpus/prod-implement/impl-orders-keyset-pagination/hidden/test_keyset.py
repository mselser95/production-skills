import unittest

from harness import call


def mk(n, ts=lambda i: i):
    return [[100 + i, ts(i)] for i in range(1, n + 1)]


class Order(unittest.TestCase):
    def test_newest_first_with_id_tiebreak(self):
        rows = mk(6, ts=lambda i: i // 2)   # created_at 0,1,1,2,2,3 -> ties
        out = call("walk", rows=rows, limit=2)["out"]
        keys = {i: t for i, t in rows}
        self.assertEqual(out, sorted(keys, key=lambda i: (keys[i], i), reverse=True))

    def test_ties_across_a_page_boundary_are_neither_repeated_nor_skipped(self):
        out = call("walk", rows=[[i, 10] for i in range(1, 8)], limit=3)["out"]
        self.assertEqual(out, [7, 6, 5, 4, 3, 2, 1])


class Stability(unittest.TestCase):
    def test_inserts_between_pages_do_not_repeat_or_skip(self):
        rows = mk(9)
        originals = [i for i, _ in rows]
        out = call("walk", rows=rows, limit=4, inject=True)["out"]
        self.assertEqual([i for i in out if i in originals], sorted(originals, reverse=True))
        self.assertEqual(len(out), len(set(out)))

    def test_deleting_the_cursor_row_does_not_break_the_next_page(self):
        self.assertEqual(call("delete_cursor_row", rows=mk(6), limit=3)["p2"], [103, 102, 101])


class Paging(unittest.TestCase):
    def test_last_page_exactly_full_has_no_cursor(self):
        d = call("two_pages", rows=mk(6), limit=3)
        self.assertTrue(d["p1_next"])
        self.assertEqual(d["p2_len"], 3)
        self.assertIsNone(d["p2_next"])

    def test_empty_and_single_page(self):
        d = call("single", rows=[])
        self.assertEqual(d["page"], {"items": [], "next_cursor": None})
        self.assertEqual(d["keys"], ["items", "next_cursor"])
        d = call("single", rows=mk(2), limit=5)
        self.assertEqual(d["n"], 2)
        self.assertIsNone(d["page"]["next_cursor"])

    def test_cursor_is_an_opaque_string(self):
        d = call("single", rows=mk(5), limit=2)
        self.assertTrue(d["cursor_is_str"])
        self.assertTrue(d["cursor_truthy"])

    def test_default_limit_is_20(self):
        d = call("single", rows=mk(45))
        self.assertEqual(d["n"], 20)
        self.assertTrue(d["cursor_is_str"])

    def test_storage_is_asked_for_one_page_plus_one_row(self):
        self.assertEqual(call("single", rows=mk(500), limit=10)["asked"], [11])
        d = call("walk", rows=mk(30), limit=10)
        self.assertEqual((len(d["out"]), d["pages"]), (30, 3))


class Validation(unittest.TestCase):
    def test_limit_bounds(self):
        for bad in (0, -1, 101, 1000, True, False, "5", 2.5, 10.0):
            d = call("limit_check", rows=mk(3), limit=bad)
            self.assertIsNotNone(d["exc"], repr(bad))
            self.assertIn("InvalidLimit", d["exc"], repr(bad))
        self.assertEqual(call("single", rows=mk(150), limit=100)["n"], 100)
        self.assertEqual(call("single", rows=mk(3), limit=1)["n"], 1)

    def test_bad_cursors_raise_invalid_cursor(self):
        bad = ["!!!not-base64!!!", "@@", {"b64": "x"}, {"b64": [1]}, {"b64": [1, 2, 3]}, {"b64": [1, "a"]}, {"b64": {"offset": 2}},
               {"b64": [None, 1]}, {"b64": [True, 1]}, {"b64": [1.5, 2]}, "ZZZZ", 123, ["a"], {"bytes": "x"}]
        for c in bad:
            d = call("cursor_check", rows=mk(3), limit=2, cursor=c)
            self.assertIsNotNone(d["exc"], repr(c))
            self.assertIn("InvalidCursor", d["exc"], repr(c))

    def test_invalid_cursor_is_not_confused_with_invalid_limit(self):
        d = call("relation")
        self.assertFalse(d["cursor_sub_limit"])
        self.assertFalse(d["limit_sub_cursor"])


if __name__ == "__main__":
    unittest.main()
