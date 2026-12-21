import unittest
from harness import call


def enc(v):
    return v.replace('"', "_Q_").replace(",", "_C_").replace(" ", "_S_")


def put(exists, version=1, if_match=None, if_none=None, case="title"):
    kw = dict(exists="1" if exists else "0", version=version, case=case)
    if if_match is not None:
        kw["if_match"] = enc(if_match)
    if if_none is not None:
        kw["if_none_match"] = enc(if_none)
    return call("put", **kw)


class PutDocument(unittest.TestCase):
    def test_create_paths(self):
        r = put(False)
        self.assertEqual((r["status"], r["etag"], r["after"]["version"]), (201, '"1"', 1))
        self.assertEqual(put(False, if_none="*")["status"], 201)
        r = put(False, if_match='"1"')
        self.assertEqual((r["status"], r["payload"], r["after"]), (412, {"error": "precondition_failed"}, None))
        self.assertEqual(put(False, if_match="*")["status"], 412)

    def test_existing_without_a_precondition_is_428_and_untouched(self):
        r = put(True, version=3)
        self.assertEqual((r["status"], r["payload"]), (428, {"error": "precondition_required"}))
        self.assertEqual(r["after"], r["before"])
        self.assertEqual(r["after"]["version"], 3)

    def test_matching_tag_replaces_and_bumps_by_one(self):
        r = put(True, version=3, if_match='"3"')
        self.assertEqual((r["status"], r["etag"], r["payload"]), (200, '"4"', {"id": "d", "version": 4}))
        self.assertEqual((r["after"]["version"], r["after"]["body"]), (4, "NEW"))

    def test_mismatch_is_412_with_the_current_tag_and_untouched(self):
        for tag in ['"2"', '"4"', '"30"']:
            r = put(True, version=3, if_match=tag)
            self.assertEqual((r["status"], r["etag"], r["payload"]), (412, '"3"', {"error": "precondition_failed"}), tag)
            self.assertEqual(r["after"], r["before"], tag)

    def test_star_weak_list_and_whitespace(self):
        for v in ["*", 'W/"3"', '"1", "2", "3"', '  "3"  ', '"9",W/"3"', ' W/"1" , "3" ']:
            r = put(True, version=3, if_match=v)
            self.assertEqual((r["status"], r["after"]["version"]), (200, 4), v)
        r = put(True, version=3, if_match='"1", W/"2"')
        self.assertEqual(r["status"], 412)

    def test_header_names_are_case_insensitive(self):
        for case in ["lower", "upper", "title", "mixed"]:
            self.assertEqual(put(True, version=2, if_match='"2"', case=case)["status"], 200, case)
            self.assertEqual(put(True, version=2, if_match='"1"', case=case)["status"], 412, case)
            self.assertEqual(put(True, version=2, if_none="*", case=case)["status"], 412, case)
            self.assertEqual(put(False, if_none="*", case=case)["status"], 201, case)

    def test_if_none_match_star_never_overwrites(self):
        r = put(True, version=2, if_none="*")
        self.assertEqual((r["status"], r["etag"], r["payload"]), (412, '"2"', {"error": "precondition_failed"}))
        self.assertEqual(r["after"], r["before"])

    def test_malformed_is_400_first_and_untouched(self):
        for bad in ["", "2", '"x"', '*, "2"', '"2", *', "W/2", '"2";', 'W/ "2"', '"-1"']:
            for exists in (True, False):
                r = put(exists, version=2, if_match=bad)
                self.assertEqual((r["status"], r["payload"]), (400, {"error": "bad_request"}), (bad, exists))
                self.assertEqual(r["after"], r["before"], (bad, exists))
        for bad in ["x", '"2"', ""]:
            r = put(True, version=2, if_none=bad)
            self.assertEqual(r["status"], 400, bad)
        self.assertEqual(put(True, version=2, if_match='"2"', if_none="*")["status"], 400)
        self.assertEqual(put(False, if_match='"2"', if_none="*")["status"], 400)


if __name__ == "__main__":
    unittest.main()
