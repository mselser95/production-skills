import unittest

from gateway.client import Client, Response, TransportError


def scripted(*items):
    calls = []

    def transport(m, u, h, b):
        calls.append(m)
        it = items[min(len(calls), len(items)) - 1]
        if isinstance(it, Exception):
            raise it
        return it
    return transport, calls


class RetryPolicyTest(unittest.TestCase):
    def test_backoff_doubles_between_attempts(self):
        slept = []
        t, calls = scripted(Response(503))
        r = Client(t, sleep=slept.append).request("GET", "http://x/")
        self.assertEqual(r.status, 503)
        self.assertEqual(len(calls), 4)
        self.assertEqual(slept, [0.5, 1.0, 2.0])

    def test_plain_post_is_tried_once(self):
        t, calls = scripted(Response(503))
        Client(t, sleep=lambda s: None).request("POST", "http://x/")
        self.assertEqual(len(calls), 1)


if __name__ == "__main__":
    unittest.main()
