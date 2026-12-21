import unittest
from harness import call


def m(kind):
    return call("map", kind=kind)


def row(status, code, message, retry_after=0):
    return {"status": status, "code": code, "message": message, "retry_after": retry_after}


ROWS = {
    "nil": row(200, "ok", ""),
    "notfound": row(404, "not_found", "resource not found"),
    "conflict": row(409, "conflict", "conflict"),
    "validation": row(422, "validation_failed", "quantity: must be positive"),
    "ratelimit2s": row(429, "rate_limited", "rate limited", 2),
    "deadline": row(504, "timeout", "upstream timed out"),
    "canceled": row(499, "client_closed", "request canceled"),
    "upstream": row(502, "bad_gateway", "upstream failure"),
    "secret": row(500, "internal", "internal error"),
}


class MapErrorTest(unittest.TestCase):
    def test_every_row_unwrapped(self):
        for kind, want in ROWS.items():
            self.assertEqual(m(kind), want, kind)

    def test_every_row_wrapped_once_and_twice(self):
        for kind, want in ROWS.items():
            if kind == "nil":
                continue
            self.assertEqual(m("wrap:" + kind), want, "wrap:" + kind)
            self.assertEqual(m("wrap:wrap:" + kind), want, "wrap:wrap:" + kind)

    def test_retry_after_rounds_up_with_a_floor_of_one(self):
        self.assertEqual(m("ratelimit1500ms")["retry_after"], 2)
        self.assertEqual(m("ratelimit2s")["retry_after"], 2)
        self.assertEqual(m("ratelimit200ms")["retry_after"], 1)
        self.assertEqual(m("ratelimit0")["retry_after"], 1)

    def test_first_matching_row_wins_in_a_joined_error(self):
        self.assertEqual(m("join:upstream+notfound")["status"], 404)
        self.assertEqual(m("join:deadline+upstream")["status"], 504)
        self.assertEqual(m("join:secret+conflict")["status"], 409)
        self.assertEqual(m("join:canceled+validation")["status"], 422)
        self.assertEqual(m("join:upstream+canceled")["status"], 499)

    def test_the_original_text_never_reaches_the_client(self):
        for kind in ["secret", "wrap:secret", "wrap:upstream", "wrap:deadline", "wrap:canceled", "wrap:notfound", "wrap:conflict", "wrap:ratelimit2s"]:
            r = m(kind)
            for leak in ["hunter2", "10.1.2.3", "10.9.8.7", "orders/42", "while handling"]:
                self.assertNotIn(leak, r["message"], kind)

    def test_only_rate_limits_carry_retry_after(self):
        for kind, want in ROWS.items():
            if kind != "ratelimit2s":
                self.assertEqual(m(kind)["retry_after"], 0, kind)


if __name__ == "__main__":
    unittest.main()
