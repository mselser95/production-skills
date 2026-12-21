import unittest

from orders.listing import list_orders
from orders.repo import OrderRepo


def repo(n):
    return OrderRepo([{"id": 100 + i, "created_at": i} for i in range(1, n + 1)])


class ListingTest(unittest.TestCase):
    def test_first_page_is_newest_first(self):
        page = list_orders(repo(5), limit=2)
        self.assertEqual([r["created_at"] for r in page["items"]], [5, 4])
        self.assertIsNotNone(page["next_cursor"])

    def test_following_the_cursor_walks_the_whole_list(self):
        r = repo(5)
        seen, cur = [], None
        while True:
            page = list_orders(r, limit=2, cursor=cur)
            seen += [x["created_at"] for x in page["items"]]
            cur = page["next_cursor"]
            if cur is None:
                break
        self.assertEqual(seen, [5, 4, 3, 2, 1])


if __name__ == "__main__":
    unittest.main()
