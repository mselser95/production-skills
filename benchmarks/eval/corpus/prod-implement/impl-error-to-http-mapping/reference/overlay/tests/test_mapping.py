import unittest

from service.errors import NotFound, RateLimited
from web.errors import to_response


class MappingTest(unittest.TestCase):
    def test_not_found(self):
        self.assertEqual(to_response(NotFound("no such order"), "r")[0], 404)

    def test_unknown_error_hides_its_text(self):
        status, body = to_response(RuntimeError("password=hunter2"), "r")
        self.assertEqual(status, 500)
        self.assertNotIn("hunter2", str(body))

    def test_rate_limit_carries_retry_after(self):
        self.assertEqual(to_response(RateLimited(7), "r")[1]["retry_after"], 7)


if __name__ == "__main__":
    unittest.main()
