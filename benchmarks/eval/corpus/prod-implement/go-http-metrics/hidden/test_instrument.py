import math
import unittest
from harness import call

ROUTES = "/orders,/orders/{id},/orders/{id}/lines,/health"


def run(reqs, routes=ROUTES):
    r = call("run", routes=routes, reqs=";".join(reqs))
    series = {}
    for line in r["lines"]:
        name, _, val = line.rpartition(" ")
        series[name] = float(val)
    r["series"] = series
    return r


def counter(code, method, route):
    return 'http_requests_total{code="%s",method="%s",route="%s"}' % (code, method, route)


class InstrumentTest(unittest.TestCase):
    def test_counter_labels_use_the_route_template(self):
        r = run(["GET /orders/17 s200 10", "GET /orders/99 s200 10", "POST /orders s201 10", "GET /orders/5/lines s200 10"])
        s = r["series"]
        self.assertEqual(s[counter(200, "GET", "/orders/{id}")], 2)
        self.assertEqual(s[counter(201, "POST", "/orders")], 1)
        self.assertEqual(s[counter(200, "GET", "/orders/{id}/lines")], 1)

    def test_unmatched_paths_become_other_and_never_leak(self):
        r = run(["GET /orders/ s404 1", "GET /secret/abc123 s404 1", "GET /orders/1/2/3 s404 1", "GET /health/ s404 1"])
        self.assertEqual(r["series"][counter(404, "GET", "other")], 4)
        text = "\n".join(r["lines"])
        for leak in ["abc123", "secret", "/orders/1/2/3"]:
            self.assertNotIn(leak, text)

    def test_first_matching_template_wins(self):
        r = run(["GET /orders/new s200 1"], routes="/orders/new,/orders/{id}")
        self.assertIn(counter(200, "GET", "/orders/new"), r["series"])
        r = run(["GET /orders/new s200 1"], routes="/orders/{id},/orders/new")
        self.assertIn(counter(200, "GET", "/orders/{id}"), r["series"])

    def test_unknown_methods_are_other(self):
        r = run(["BREW /health s200 1", "DELETE /health s200 1", "get /health s200 1"])
        s = r["series"]
        self.assertEqual(s[counter(200, "other", "/health")], 2)
        self.assertEqual(s[counter(200, "DELETE", "/health")], 1)

    def test_status_rules(self):
        r = run(["GET /health none 1", "GET /health write 1", "GET /health twice 1", "GET /health s503 1"])
        s = r["series"]
        self.assertEqual(s[counter(200, "GET", "/health")], 2)
        self.assertEqual(s[counter(201, "GET", "/health")], 1)
        self.assertEqual(s[counter(503, "GET", "/health")], 1)
        self.assertNotIn(counter(500, "GET", "/health"), s)
        self.assertNotIn(counter(0, "GET", "/health"), s)

    def test_duration_buckets_and_sum_come_from_the_injected_clock(self):
        r = run(["GET /health s200 30", "GET /health s200 200", "GET /health s200 20000"])
        s = r["series"]
        b = lambda le: s['http_request_duration_seconds_bucket{route="/health",le="%s"}' % le]
        self.assertEqual([b(x) for x in ["0.005", "0.01", "0.025"]], [0, 0, 0])
        self.assertEqual([b(x) for x in ["0.05", "0.1"]], [1, 1])
        self.assertEqual([b(x) for x in ["0.25", "10"]], [2, 2])
        self.assertEqual(b("+Inf"), 3)
        self.assertEqual(s['http_request_duration_seconds_count{route="/health"}'], 3)
        self.assertTrue(math.isclose(s['http_request_duration_seconds_sum{route="/health"}'], 20.23, rel_tol=1e-9))

    def test_all_eleven_finite_buckets_exist(self):
        r = run(["GET /health s200 1"])
        les = [l.split('le="')[1].split('"')[0] for l in r["lines"] if l.startswith("http_request_duration_seconds_bucket")]
        self.assertEqual(les, ["0.005", "0.01", "0.025", "0.05", "0.1", "0.25", "0.5", "1", "2.5", "5", "10", "+Inf"])

    def test_clock_is_read_exactly_twice_per_request(self):
        r = run(["GET /health s200 1", "GET /health none 1", "GET /health panic 1"])
        self.assertEqual([x["now_calls"] for x in r["seen"]], [2, 2, 2])

    def test_a_panic_is_recorded_as_500_and_rethrown(self):
        r = run(["GET /orders/1 panic 40", "GET /orders/1 s200 40"])
        self.assertEqual(r["panics"], ["boom"])
        self.assertEqual(r["series"][counter(500, "GET", "/orders/{id}")], 1)
        self.assertEqual(r["series"]['http_request_duration_seconds_count{route="/orders/{id}"}'], 2)

    def test_the_client_sees_the_handlers_response(self):
        r = run(["GET /health s418 1", "GET /health write 1"])
        self.assertEqual(r["seen"][0]["status"], 418)
        self.assertEqual(r["seen"][0]["x_seen"], "1")
        self.assertEqual(r["seen"][1]["body"], "hello")
        self.assertEqual(r["seen"][1]["status"], 200)


if __name__ == "__main__":
    unittest.main()
