import unittest

from gateway.client import Client, Response, TransportError


class ClientTest(unittest.TestCase):
    def test_success_is_returned_without_sleeping(self):
        slept = []
        c = Client(lambda m, u, h, b: Response(200), sleep=slept.append)
        self.assertEqual(c.request("GET", "http://x/").status, 200)
        self.assertEqual(slept, [])

    def test_get_recovers_after_a_503(self):
        seq = [Response(503), Response(200)]
        c = Client(lambda m, u, h, b: seq.pop(0), sleep=lambda s: None)
        self.assertEqual(c.request("GET", "http://x/").status, 200)

    def test_transport_error_surfaces_when_it_never_recovers(self):
        def boom(m, u, h, b):
            raise TransportError("reset")
        c = Client(boom, sleep=lambda s: None)
        with self.assertRaises(TransportError):
            c.request("GET", "http://x/")


if __name__ == "__main__":
    unittest.main()
