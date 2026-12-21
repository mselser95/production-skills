import json
import unittest

from harness import call


def respond(exc, rid="r"):
    d = call("respond", exc=exc, rid=rid)
    return d["status"], d["body"]


def svc(name, *args):
    return {"svc": name, "args": list(args)}


def bi(name, *args):
    return {"builtin": name, "args": list(args)}


class Mapped(unittest.TestCase):
    def test_not_found(self):
        st, b = respond(svc("NotFound", "order 7 not found"), "rq1")
        self.assertEqual(st, 404)
        self.assertEqual(b, {"error": "not_found", "message": "order 7 not found", "request_id": "rq1"})

    def test_version_conflict(self):
        st, b = respond(svc("VersionConflict", 12), "rq2")
        self.assertEqual(st, 409)
        self.assertEqual(b["error"], "conflict")
        self.assertEqual(b["current_version"], 12)
        self.assertEqual(b["request_id"], "rq2")

    def test_version_conflict_with_version_zero_keeps_the_field(self):
        self.assertEqual(respond(svc("VersionConflict", 0))[1]["current_version"], 0)

    def test_validation_failed_copies_fields(self):
        d = call("fields_copy")
        self.assertEqual(d["status"], 422)
        self.assertEqual(d["error"], "validation_failed")
        self.assertEqual(d["fields"], {"amount": "must be positive"})
        self.assertFalse(d["is_same_object"])
        self.assertEqual(d["original_after"], {"amount": "must be positive"})

    def test_upstream_timeout_message_is_fixed_and_hides_detail(self):
        st, b = respond(svc("UpstreamTimeout", "connect to db-7.internal:5432 timed out"), "rq4")
        self.assertEqual(st, 504)
        self.assertEqual(b["error"], "upstream_timeout")
        self.assertEqual(b["message"], "upstream timed out")
        self.assertEqual(b["retry_after"], 1)
        self.assertNotIn("db-7", json.dumps(b))

    def test_rate_limited(self):
        st, b = respond(svc("RateLimited", 30), "rq5")
        self.assertEqual(st, 429)
        self.assertEqual(b["error"], "rate_limited")
        self.assertEqual(b["retry_after"], 30)


class Generic(unittest.TestCase):
    def test_unknown_exceptions_are_500_without_their_text(self):
        for exc in (bi("RuntimeError", "password=hunter2"), bi("KeyError", "secret-key"), bi("ValueError", "bad input from client"),
                    bi("Exception", "SELECT * FROM users"), bi("ZeroDivisionError", "division by zero")):
            st, b = respond(exc, "rq6")
            self.assertEqual(st, 500)
            self.assertEqual(b["error"], "internal")
            self.assertEqual(b["message"], "internal error")
            self.assertEqual(b["request_id"], "rq6")
            blob = json.dumps(b)
            for leak in ("hunter2", "secret-key", "bad input", "SELECT", "division"):
                self.assertNotIn(leak, blob)

    def test_the_base_service_error_is_not_mapped_to_anything_specific(self):
        st, b = respond(svc("ServiceError", "internal detail"))
        self.assertEqual(st, 500)
        self.assertNotIn("internal detail", json.dumps(b))


class Hierarchy(unittest.TestCase):
    def test_subclass_maps_like_parent(self):
        d = call("subclasses")
        self.assertEqual(d["missing"], 404)
        self.assertEqual(d["limit"], [429, 5])

    def test_first_match_in_the_documented_order_wins(self):
        d = call("precedence")
        self.assertEqual(d["both"], 404)
        self.assertEqual(d["both2"], 409)


class Shape(unittest.TestCase):
    def test_request_id_in_every_body(self):
        excs = [svc("NotFound", "a"), svc("VersionConflict", 1), svc("ValidationFailed", {}), svc("UpstreamTimeout", "t"),
                svc("RateLimited", 1), bi("RuntimeError", "z")]
        for e in excs:
            self.assertEqual(respond(e, "rid-9")[1]["request_id"], "rid-9")

    def test_body_is_json_serialisable(self):
        for e in (svc("VersionConflict", 3), svc("ValidationFailed", {"a": "b"}), svc("RateLimited", 2), bi("RuntimeError", "q")):
            json.dumps(respond(e)[1])


if __name__ == "__main__":
    unittest.main()
