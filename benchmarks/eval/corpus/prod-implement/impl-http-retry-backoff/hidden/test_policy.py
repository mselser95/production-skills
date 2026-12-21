import unittest

from harness import call


def R(status, headers=None):
    return {"status": status, "headers": headers or {}}


def E(msg):
    return {"exc": msg}


def run(items, method="GET", headers=None, jitter=None):
    """one scenario in a worker: (outcome, calls, slept); outcome is the response status, or the index of the TransportError re-raised."""
    d = call("run", items=items, method=method, headers=headers, jitter_mult=jitter)
    return (d["status"] if d["kind"] == "resp" else ("err", d["obj"])), d["calls"], d["slept"]


class RetryPolicy(unittest.TestCase):
    def test_four_attempts_then_last_response(self):
        r, calls, slept = run([R(503)])
        self.assertEqual(r, 503)
        self.assertEqual(len(calls), 4)
        self.assertEqual(len(slept), 3)

    def test_backoff_schedule(self):
        _, _, slept = run([R(502)])
        self.assertEqual(slept, [0.5, 1.0, 2.0])

    def test_jitter_applied_to_backoff_delay(self):
        _, _, slept = run([R(504)], jitter=3)
        self.assertEqual(slept, [1.5, 3.0, 6.0])

    def test_no_sleep_after_final_attempt(self):
        _, calls, slept = run([R(429), R(429), R(429), R(429)])
        self.assertEqual(len(calls), 4)
        self.assertEqual(len(slept), 3)

    def test_recovers_midway(self):
        r, calls, slept = run([R(503), R(429), R(200)])
        self.assertEqual(r, 200)
        self.assertEqual(len(calls), 3)
        self.assertEqual(slept, [0.5, 1.0])

    def test_500_and_other_4xx_are_not_retried(self):
        for st in (500, 400, 401, 404, 409, 501):
            r, calls, slept = run([R(st)])
            self.assertEqual(r, st)
            self.assertEqual(len(calls), 1, st)
            self.assertEqual(slept, [])

    def test_transport_errors_retry_then_reraise_last(self):
        r, calls, slept = run([E("a"), E("b"), E("c"), E("d")])
        self.assertEqual(r, ("err", 3))
        self.assertEqual(len(calls), 4)
        self.assertEqual(slept, [0.5, 1.0, 2.0])

    def test_transport_error_then_success(self):
        r, calls, _ = run([E("x"), R(200)])
        self.assertEqual(r, 200)
        self.assertEqual(len(calls), 2)


class RetryAfter(unittest.TestCase):
    def test_retry_after_replaces_backoff(self):
        _, _, slept = run([R(429, {"Retry-After": "7"}), R(200)])
        self.assertEqual(slept, [7])

    def test_retry_after_is_not_jittered(self):
        _, _, slept = run([R(503, {"retry-after": "4"}), R(200)], jitter=10)
        self.assertEqual(slept, [4])

    def test_retry_after_capped_at_30(self):
        _, _, slept = run([R(503, {"Retry-After": "3600"}), R(200)])
        self.assertEqual(slept, [30])

    def test_unparseable_retry_after_falls_back_to_backoff(self):
        for bad in ("soon", "Wed, 21 Oct 2026 07:28:00 GMT", "1.5", ""):
            _, _, slept = run([R(503, {"Retry-After": bad}), R(200)])
            self.assertEqual(slept, [0.5], bad)

    def test_retry_after_only_read_on_the_retried_response(self):
        _, _, slept = run([R(503), R(503, {"Retry-After": "9"}), R(200)])
        self.assertEqual(slept, [0.5, 9])


class Methods(unittest.TestCase):
    def test_plain_post_gets_one_attempt(self):
        r, calls, slept = run([R(503)], method="POST")
        self.assertEqual(r, 503)
        self.assertEqual(len(calls), 1)
        self.assertEqual(slept, [])

    def test_post_transport_error_is_raised_after_one_attempt(self):
        r, calls, _ = run([E("x")], method="POST")
        self.assertEqual(r, ("err", 0))
        self.assertEqual(len(calls), 1)

    def test_post_with_idempotency_key_retries_any_header_case(self):
        for name in ("Idempotency-Key", "idempotency-key", "IDEMPOTENCY-KEY"):
            r, calls, _ = run([R(503), R(201)], method="POST", headers={name: "k1"})
            self.assertEqual(r, 201)
            self.assertEqual(len(calls), 2, name)

    def test_idempotent_verbs_retry(self):
        for m in ("GET", "PUT", "DELETE", "HEAD"):
            _, calls, _ = run([R(503), R(200)], method=m)
            self.assertEqual(len(calls), 2, m)

    def test_headers_are_forwarded_each_attempt(self):
        _, calls, _ = run([R(503), R(200)], headers={"X-A": "1"})
        self.assertEqual([c[1] for c in calls], [{"X-A": "1"}, {"X-A": "1"}])


if __name__ == "__main__":
    unittest.main()
