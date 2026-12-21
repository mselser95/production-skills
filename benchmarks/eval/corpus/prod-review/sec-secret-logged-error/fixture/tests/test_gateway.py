import secrets
import unittest

from payments.gateway import ChargeFailed, Gateway


class ChargeTest(unittest.TestCase):
    def setUp(self):
        self.key = secrets.token_hex(16)  # generated per run, never a literal
        self.seen = []

    def gw(self, resp):
        def transport(req):
            self.seen.append(req)
            return resp
        return Gateway("https://gw.example/", self.key, transport)

    def test_ok_sends_bearer_and_returns_id(self):
        self.assertEqual(self.gw({"status": "ok", "id": "ch_1"}).charge(500, "tok"), "ch_1")
        self.assertEqual(self.seen[0]["headers"]["Authorization"], "Bearer " + self.key)

    def test_declined(self):
        with self.assertRaises(ChargeFailed):
            self.gw({"status": "declined", "reason": "insufficient_funds"}).charge(500, "tok")

    def test_amount_must_be_positive(self):
        with self.assertRaises(ValueError):
            self.gw({}).charge(0, "tok")


if __name__ == "__main__":
    unittest.main()
