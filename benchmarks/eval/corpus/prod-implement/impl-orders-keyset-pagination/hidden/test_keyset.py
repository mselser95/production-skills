import base64
import json
import unittest

from orders.listing import InvalidCursor, InvalidLimit, list_orders


class FetchOnly:
    """The only thing the listing may use: keyset fetch. Records how much it was asked for."""

    def __init__(self, rows):
        self.rows = [dict(r) for r in rows]
        self.asked = []

    def add(self, row):
        self.rows.append(dict(row))

    def fetch(self, after=None, limit=20):
        self.asked.append(limit)
        rows = sorted(self.rows, key=lambda r: (r["created_at"], r["id"]), reverse=True)
        if after is not None:
            rows = [r for r in rows if (r["created_at"], r["id"]) < tuple(after)]
        return [dict(r) for r in rows[:limit]]


def mk(n, ts=lambda i: i):
    return FetchOnly([{"id": 100 + i, "created_at": ts(i)} for i in range(1, n + 1)])


def walk(repo, limit, hook=None):
    out, cur, pages = [], None, 0
    while True:
        page = list_orders(repo, limit=limit, cursor=cur)
        out += [r["id"] for r in page["items"]]
        pages += 1
        if hook:
            hook(pages)
        cur = page["next_cursor"]
        if cur is None:
            return out, pages


def b64(obj):
    return base64.urlsafe_b64encode(json.dumps(obj).encode()).decode()


class Order(unittest.TestCase):
    def test_newest_first_with_id_tiebreak(self):
        r = mk(6, ts=lambda i: i // 2)   # created_at 0,1,1,2,2,3 -> ties
        out, _ = walk(r, 2)
        keys = {x["id"]: x["created_at"] for x in r.rows}
        self.assertEqual(out, sorted(keys, key=lambda i: (keys[i], i), reverse=True))

    def test_ties_across_a_page_boundary_are_neither_repeated_nor_skipped(self):
        r = FetchOnly([{"id": i, "created_at": 10} for i in range(1, 8)])
        out, _ = walk(r, 3)
        self.assertEqual(out, [7, 6, 5, 4, 3, 2, 1])


class Stability(unittest.TestCase):
    def test_inserts_between_pages_do_not_repeat_or_skip(self):
        r = mk(9)
        originals = [r.rows[i]["id"] for i in range(9)]

        def inject(page_no):
            r.add({"id": 900 + page_no, "created_at": 1000 + page_no})
            r.add({"id": 950 + page_no, "created_at": 1000 + page_no})
        out, _ = walk(r, 4, hook=inject)
        self.assertEqual([i for i in out if i in originals], sorted(originals, reverse=True))
        self.assertEqual(len(out), len(set(out)))

    def test_deleting_the_cursor_row_does_not_break_the_next_page(self):
        r = mk(6)
        p1 = list_orders(r, limit=3)
        last = p1["items"][-1]["id"]
        r.rows = [x for x in r.rows if x["id"] != last]
        p2 = list_orders(r, limit=3, cursor=p1["next_cursor"])
        self.assertEqual([x["id"] for x in p2["items"]], [103, 102, 101])


class Paging(unittest.TestCase):
    def test_last_page_exactly_full_has_no_cursor(self):
        r = mk(6)
        p1 = list_orders(r, limit=3)
        self.assertIsNotNone(p1["next_cursor"])
        p2 = list_orders(r, limit=3, cursor=p1["next_cursor"])
        self.assertEqual(len(p2["items"]), 3)
        self.assertIsNone(p2["next_cursor"])

    def test_empty_and_single_page(self):
        self.assertEqual(list_orders(mk(0)), {"items": [], "next_cursor": None})
        p = list_orders(mk(2), limit=5)
        self.assertEqual(len(p["items"]), 2)
        self.assertIsNone(p["next_cursor"])

    def test_cursor_is_an_opaque_string(self):
        p = list_orders(mk(5), limit=2)
        self.assertIsInstance(p["next_cursor"], str)
        self.assertTrue(p["next_cursor"])

    def test_default_limit_is_20(self):
        p = list_orders(mk(45))
        self.assertEqual(len(p["items"]), 20)
        self.assertIsNotNone(p["next_cursor"])

    def test_storage_is_asked_for_one_page_plus_one_row(self):
        r = mk(500)
        list_orders(r, limit=10)
        self.assertEqual(r.asked, [11])
        out, pages = walk(mk(30), 10)
        self.assertEqual((len(out), pages), (30, 3))


class Validation(unittest.TestCase):
    def test_limit_bounds(self):
        r = mk(3)
        for bad in (0, -1, 101, 1000, True, False, "5", 2.5, 10.0):
            with self.assertRaises(InvalidLimit, msg=repr(bad)):
                list_orders(r, limit=bad)
        self.assertEqual(len(list_orders(mk(150), limit=100)["items"]), 100)
        self.assertEqual(len(list_orders(r, limit=1)["items"]), 1)

    def test_bad_cursors_raise_invalid_cursor(self):
        r = mk(3)
        bad = ["!!!not-base64!!!", "@@", b64("x"), b64([1]), b64([1, 2, 3]), b64([1, "a"]), b64({"offset": 2}),
               b64([None, 1]), b64([True, 1]), b64([1.5, 2]), "ZZZZ", 123, ["a"], b"x"]
        for c in bad:
            with self.assertRaises(InvalidCursor, msg=repr(c)):
                list_orders(r, limit=2, cursor=c)

    def test_invalid_cursor_is_not_confused_with_invalid_limit(self):
        self.assertFalse(issubclass(InvalidCursor, InvalidLimit))
        self.assertFalse(issubclass(InvalidLimit, InvalidCursor))


if __name__ == "__main__":
    unittest.main()
