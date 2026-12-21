import unittest

from gateway.client import Client, Response, TransportError


def scripted(*items):
    calls = []

    def transport(method, url, headers, body):
        calls.append((method, dict(headers)))
        it = items[min(len(calls), len(items)) - 1]
        if isinstance(it, Exception):
            raise it
        return it
    return transport, calls


def run(items, method="GET", headers=None, jitter=None):
    t, calls = scripted(*items)
    slept = []
    c = Client(t, sleep=slept.append, jitter=jitter)
    try:
        r = c.request(method, "http://up/x", headers=headers)
    except TransportError as e:
        r = e
    return r, calls, slept


class RetryPolicy(unittest.TestCase):
    def test_four_attempts_then_last_response(self):
        r, calls, slept = run([Response(503)])
        self.assertEqual(r.status, 503)
        self.assertEqual(len(calls), 4)
        self.assertEqual(len(slept), 3)

    def test_backoff_schedule(self):
        _, _, slept = run([Response(502)])
        self.assertEqual(slept, [0.5, 1.0, 2.0])

    def test_jitter_applied_to_backoff_delay(self):
        _, _, slept = run([Response(504)], jitter=lambda d: d * 3)
        self.assertEqual(slept, [1.5, 3.0, 6.0])

    def test_no_sleep_after_final_attempt(self):
        _, calls, slept = run([Response(429), Response(429), Response(429), Response(429)])
        self.assertEqual(len(calls), 4)
        self.assertEqual(len(slept), 3)

    def test_recovers_midway(self):
        r, calls, slept = run([Response(503), Response(429), Response(200)])
        self.assertEqual(r.status, 200)
        self.assertEqual(len(calls), 3)
        self.assertEqual(slept, [0.5, 1.0])

    def test_500_and_other_4xx_are_not_retried(self):
        for st in (500, 400, 401, 404, 409, 501):
            r, calls, slept = run([Response(st)])
            self.assertEqual(r.status, st)
            self.assertEqual(len(calls), 1, st)
            self.assertEqual(slept, [])

    def test_transport_errors_retry_then_reraise_last(self):
        errs = [TransportError("a"), TransportError("b"), TransportError("c"), TransportError("d")]
        r, calls, slept = run(errs)
        self.assertIs(r, errs[3])
        self.assertEqual(len(calls), 4)
        self.assertEqual(slept, [0.5, 1.0, 2.0])

    def test_transport_error_then_success(self):
        r, calls, _ = run([TransportError("x"), Response(200)])
        self.assertEqual(r.status, 200)
        self.assertEqual(len(calls), 2)


class RetryAfter(unittest.TestCase):
    def test_retry_after_replaces_backoff(self):
        _, _, slept = run([Response(429, {"Retry-After": "7"}), Response(200)])
        self.assertEqual(slept, [7])

    def test_retry_after_is_not_jittered(self):
        _, _, slept = run([Response(503, {"retry-after": "4"}), Response(200)], jitter=lambda d: d * 10)
        self.assertEqual(slept, [4])

    def test_retry_after_capped_at_30(self):
        _, _, slept = run([Response(503, {"Retry-After": "3600"}), Response(200)])
        self.assertEqual(slept, [30])

    def test_unparseable_retry_after_falls_back_to_backoff(self):
        for bad in ("soon", "Wed, 21 Oct 2026 07:28:00 GMT", "1.5", ""):
            _, _, slept = run([Response(503, {"Retry-After": bad}), Response(200)])
            self.assertEqual(slept, [0.5], bad)

    def test_retry_after_only_read_on_the_retried_response(self):
        _, _, slept = run([Response(503), Response(503, {"Retry-After": "9"}), Response(200)])
        self.assertEqual(slept, [0.5, 9])


class Methods(unittest.TestCase):
    def test_plain_post_gets_one_attempt(self):
        r, calls, slept = run([Response(503)], method="POST")
        self.assertEqual(r.status, 503)
        self.assertEqual(len(calls), 1)
        self.assertEqual(slept, [])

    def test_post_transport_error_is_raised_after_one_attempt(self):
        r, calls, _ = run([TransportError("x")], method="POST")
        self.assertIsInstance(r, TransportError)
        self.assertEqual(len(calls), 1)

    def test_post_with_idempotency_key_retries_any_header_case(self):
        for name in ("Idempotency-Key", "idempotency-key", "IDEMPOTENCY-KEY"):
            r, calls, _ = run([Response(503), Response(201)], method="POST", headers={name: "k1"})
            self.assertEqual(r.status, 201)
            self.assertEqual(len(calls), 2, name)

    def test_idempotent_verbs_retry(self):
        for m in ("GET", "PUT", "DELETE", "HEAD"):
            _, calls, _ = run([Response(503), Response(200)], method=m)
            self.assertEqual(len(calls), 2, m)

    def test_headers_are_forwarded_each_attempt(self):
        _, calls, _ = run([Response(503), Response(200)], headers={"X-A": "1"})
        self.assertEqual([c[1] for c in calls], [{"X-A": "1"}, {"X-A": "1"}])


if __name__ == "__main__":
    unittest.main()
