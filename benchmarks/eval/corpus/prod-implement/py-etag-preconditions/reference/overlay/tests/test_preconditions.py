import unittest

from docstore.api import put_document
from docstore.store import Store


def seeded():
    s = Store()
    s.create("d", "v1")
    s.replace("d", "v2")            # version 2
    return s


class Preconditions(unittest.TestCase):
    def test_match_replaces_and_bumps_once(self):
        s = seeded()
        status, h, p = put_document(s, "d", "v3", {"if-match": '"2"'})
        self.assertEqual((status, h["ETag"], p["version"]), (200, '"3"', 3))

    def test_mismatch_is_412_and_changes_nothing(self):
        s = seeded()
        status, h, p = put_document(s, "d", "x", {"If-Match": '"1"'})
        self.assertEqual((status, h["ETag"], p), (412, '"2"', {"error": "precondition_failed"}))
        self.assertEqual(s.get("d")["body"], "v2")

    def test_no_header_on_existing_is_428(self):
        s = seeded()
        self.assertEqual(put_document(s, "d", "x", {})[0], 428)
        self.assertEqual(s.get("d")["version"], 2)

    def test_star_weak_and_lists(self):
        s = seeded()
        self.assertEqual(put_document(s, "d", "a", {"IF-MATCH": "*"})[0], 200)
        self.assertEqual(put_document(s, "d", "b", {"If-Match": 'W/"3"'})[0], 200)
        self.assertEqual(put_document(s, "d", "c", {"If-Match": '"1", "9" , "4"'})[0], 200)

    def test_malformed_and_none_match(self):
        s = seeded()
        for bad in ["", "2", '"x"', '*, "2"', 'W/2']:
            self.assertEqual(put_document(s, "d", "x", {"If-Match": bad})[0], 400, bad)
        self.assertEqual(put_document(s, "d", "x", {"If-None-Match": "*"})[0], 412)
        self.assertEqual(put_document(Store(), "n", "x", {"If-None-Match": "*"})[0], 201)
        self.assertEqual(put_document(Store(), "n", "x", {"If-Match": '"1"'})[0], 412)


if __name__ == "__main__":
    unittest.main()
