import unittest

from web.errors import to_response


class ToResponseTest(unittest.TestCase):
    def test_every_body_carries_the_request_id(self):
        status, body = to_response(RuntimeError("x"), "req-1")
        self.assertEqual(status, 500)
        self.assertEqual(body["request_id"], "req-1")
        self.assertEqual(body["error"], "internal")


if __name__ == "__main__":
    unittest.main()
