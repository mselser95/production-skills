import unittest
from harness import call


def flat(pages):
    return [i for p in pages for i in p]


class CursorPagingTest(unittest.TestCase):
    def test_plain_walk_in_pages(self):
        r = call("walk", total=7, limit=3, mutate="none")
        self.assertEqual(r["pages"], [[1, 2, 3], [4, 5, 6], [7]])
        self.assertTrue(r["finished"])

    def test_boundary_walk_has_no_empty_trailing_page(self):
        r = call("walk", total=6, limit=3, mutate="none")
        self.assertEqual(r["pages"], [[1, 2, 3], [4, 5, 6]])
        r = call("walk", total=3, limit=100, mutate="none")
        self.assertEqual(r["pages"], [[1, 2, 3]])

    def test_empty_store(self):
        self.assertEqual(call("list", total=0, limit=10), {"ids": [], "has_next": False})

    def test_purging_what_the_client_already_has_does_not_shift_the_rest(self):
        r = call("walk", total=9, limit=3, mutate="purge")
        self.assertEqual(flat(r["pages"]), list(range(1, 10)))
        self.assertEqual(r["pages"][1], [4, 5, 6])

    def test_events_appended_mid_walk_show_up_once(self):
        r = call("walk", total=5, limit=2, mutate="append")
        self.assertEqual(flat(r["pages"]), list(range(1, 9)))

    def test_limit_bounds(self):
        self.assertEqual(call("list", total=5, limit=0), {"err": "BadLimit"})
        self.assertEqual(call("list", total=5, limit=101), {"err": "BadLimit"})
        self.assertEqual(call("list", total=150, limit=100)["ids"], list(range(1, 101)))
        self.assertEqual(call("list", total=150, limit=1)["ids"], [1])

    def test_malformed_cursors_are_refused(self):
        for c in ["", "a b", "x" * 65, "naiveé", "semi;colon", "tab\t"]:
            self.assertEqual(call("list", total=5, limit=2, cursor=c), {"err": "BadCursor"}, repr(c))

    def test_cursor_outlives_the_event_it_points_at(self):
        r = call("cursor_after_purge", total=6, limit=3)
        self.assertEqual(r["after_all_purged"], {"ids": [], "has_next": False})
        self.assertEqual(r["after_new"], {"ids": [7], "has_next": False})


if __name__ == "__main__":
    unittest.main()
