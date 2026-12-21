import json
import unittest

from service.errors import NotFound, RateLimited, UpstreamTimeout, ValidationFailed, VersionConflict
from web.errors import to_response


class Mapped(unittest.TestCase):
    def test_not_found(self):
        st, b = to_response(NotFound("order 7 not found"), "rq1")
        self.assertEqual(st, 404)
        self.assertEqual(b, {"error": "not_found", "message": "order 7 not found", "request_id": "rq1"})

    def test_version_conflict(self):
        st, b = to_response(VersionConflict(12), "rq2")
        self.assertEqual(st, 409)
        self.assertEqual(b["error"], "conflict")
        self.assertEqual(b["current_version"], 12)
        self.assertEqual(b["request_id"], "rq2")

    def test_version_conflict_with_version_zero_keeps_the_field(self):
        self.assertEqual(to_response(VersionConflict(0), "r")[1]["current_version"], 0)

    def test_validation_failed_copies_fields(self):
        fields = {"amount": "must be positive"}
        st, b = to_response(ValidationFailed(fields), "rq3")
        self.assertEqual(st, 422)
        self.assertEqual(b["error"], "validation_failed")
        self.assertEqual(b["fields"], {"amount": "must be positive"})
        self.assertIsNot(b["fields"], fields)
        b["fields"]["x"] = "y"
        self.assertEqual(fields, {"amount": "must be positive"})

    def test_upstream_timeout_message_is_fixed_and_hides_detail(self):
        st, b = to_response(UpstreamTimeout("connect to db-7.internal:5432 timed out"), "rq4")
        self.assertEqual(st, 504)
        self.assertEqual(b["error"], "upstream_timeout")
        self.assertEqual(b["message"], "upstream timed out")
        self.assertEqual(b["retry_after"], 1)
        self.assertNotIn("db-7", json.dumps(b))

    def test_rate_limited(self):
        st, b = to_response(RateLimited(30), "rq5")
        self.assertEqual(st, 429)
        self.assertEqual(b["error"], "rate_limited")
        self.assertEqual(b["retry_after"], 30)


class Generic(unittest.TestCase):
    def test_unknown_exceptions_are_500_without_their_text(self):
        for exc in (RuntimeError("password=hunter2"), KeyError("secret-key"), ValueError("bad input from client"),
                    Exception("SELECT * FROM users"), ZeroDivisionError("division by zero")):
            st, b = to_response(exc, "rq6")
            self.assertEqual(st, 500)
            self.assertEqual(b["error"], "internal")
            self.assertEqual(b["message"], "internal error")
            self.assertEqual(b["request_id"], "rq6")
            blob = json.dumps(b)
            for leak in ("hunter2", "secret-key", "bad input", "SELECT", "division"):
                self.assertNotIn(leak, blob)

    def test_the_base_service_error_is_not_mapped_to_anything_specific(self):
        from service.errors import ServiceError
        st, b = to_response(ServiceError("internal detail"), "r")
        self.assertEqual(st, 500)
        self.assertNotIn("internal detail", json.dumps(b))


class Hierarchy(unittest.TestCase):
    def test_subclass_maps_like_parent(self):
        class OrderMissing(NotFound):
            pass

        class HardLimit(RateLimited):
            pass
        self.assertEqual(to_response(OrderMissing("x"), "r")[0], 404)
        st, b = to_response(HardLimit(5), "r")
        self.assertEqual((st, b["retry_after"]), (429, 5))

    def test_first_match_in_the_documented_order_wins(self):
        class Both(RateLimited, NotFound):
            def __init__(self):
                RateLimited.__init__(self, 3)

        class Both2(UpstreamTimeout, VersionConflict):
            def __init__(self):
                VersionConflict.__init__(self, 4)
        self.assertEqual(to_response(Both(), "r")[0], 404)
        self.assertEqual(to_response(Both2(), "r")[0], 409)


class Shape(unittest.TestCase):
    def test_request_id_in_every_body(self):
        excs = [NotFound("a"), VersionConflict(1), ValidationFailed({}), UpstreamTimeout("t"), RateLimited(1), RuntimeError("z")]
        for e in excs:
            self.assertEqual(to_response(e, "rid-9")[1]["request_id"], "rid-9")

    def test_body_is_json_serialisable(self):
        for e in (VersionConflict(3), ValidationFailed({"a": "b"}), RateLimited(2), RuntimeError("q")):
            json.dumps(to_response(e, "r")[1])


if __name__ == "__main__":
    unittest.main()
