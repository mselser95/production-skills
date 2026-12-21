import unittest
from harness import call


def report(*rows):
    return call("report", rows="|".join(rows))


def codes(r):
    return [x.get("code", x["status"]) for x in r["results"]]


class ImportReport(unittest.TestCase):
    def test_good_rows_are_ok_in_order_with_repo_ids(self):
        r = report("a@x.io", "b@x.io", "c@x.io")
        self.assertEqual(r["results"], [{"index": 0, "status": "ok", "id": "id-1"}, {"index": 1, "status": "ok", "id": "id-2"}, {"index": 2, "status": "ok", "id": "id-3"}])

    def test_a_bad_row_does_not_stop_the_others(self):
        r = report("a@x.io", "nope", "b@x.io")
        self.assertEqual(codes(r), ["ok", "invalid_email", "ok"])
        self.assertEqual([c["email"] for c in r["calls"]], ["a@x.io", "b@x.io"])

    def test_email_validation_matrix(self):
        bad = ["j:{}", 'j:{"email": 5}', 'j:{"email": null}', 'j:{"email": ""}', 'j:{"email": "   "}', "@x.io", "a@", "a@@x.io", "a@b@c.io", "a b@x.io", "a@x .io", "plain", 'j:{"email": "a\\t@x.io"}']
        for b in bad:
            r = report(b)
            self.assertEqual(codes(r), ["invalid_email"], b)
            self.assertEqual(r["calls"], [], b)

    def test_non_dict_rows_are_invalid_row(self):
        r = report("j:7", 'j:"a@x.io"', "j:null", "j:[1]", "ok@x.io")
        self.assertEqual(codes(r), ["invalid_row"] * 4 + ["ok"])
        self.assertEqual(len(r["calls"]), 1)

    def test_normalisation_and_name_pass_through(self):
        r = report('j:{"email": "  MiXed@X.io\\n", "name": "Zed"}', "name:b@x.io:Bee")
        self.assertEqual(codes(r), ["ok", "ok"])
        self.assertEqual(r["calls"], [{"email": "mixed@x.io", "name": "Zed"}, {"email": "b@x.io", "name": "Bee"}])
        self.assertEqual(report("a@x.io")["calls"], [{"email": "a@x.io", "name": ""}])

    def test_duplicates_only_against_earlier_successes(self):
        r = report("a@x.io", " A@X.io", "b@x.io", "a@x.io")
        self.assertEqual(codes(r), ["ok", "duplicate", "ok", "duplicate"])
        self.assertEqual(len(r["calls"]), 2)
        r = report("bad", "bad")
        self.assertEqual(codes(r), ["invalid_email", "invalid_email"])

    def test_a_failed_row_is_not_a_duplicate_base(self):
        r = report("down@x.io", "down@x.io", "taken@x.io", "taken@x.io", "boom@x.io", "boom@x.io")
        self.assertEqual(codes(r), ["store_failed", "store_failed", "already_exists", "already_exists", "store_failed", "store_failed"])
        self.assertEqual(len(r["calls"]), 6)

    def test_store_failures_do_not_stop_the_batch(self):
        r = report("a@x.io", "down@x.io", "b@x.io", "boom@x.io", "c@x.io")
        self.assertEqual(codes(r), ["ok", "store_failed", "ok", "store_failed", "ok"])
        self.assertEqual([x["index"] for x in r["results"]], [0, 1, 2, 3, 4])

    def test_results_carry_exactly_the_documented_keys_and_no_exception_text(self):
        r = report("a@x.io", "down@x.io", "taken@x.io", "boom@x.io", "bad")
        for x in r["results"]:
            self.assertEqual(sorted(x), sorted(["index", "status", "id"] if x["status"] == "ok" else ["index", "status", "code"]))
        blob = str(r["results"])
        for leak in ["hunter2", "10.0.0.9", "secret-internal-detail", "postgres"]:
            self.assertNotIn(leak, blob)

    def test_base_exceptions_propagate_at_once(self):
        r = report("a@x.io", "stop@x.io", "b@x.io")
        self.assertEqual(r["raised"], "KeyboardInterrupt")
        self.assertEqual(len(r["calls"]), 2)

    def test_empty_batch(self):
        self.assertEqual(report()["results"], [])


if __name__ == "__main__":
    unittest.main()
