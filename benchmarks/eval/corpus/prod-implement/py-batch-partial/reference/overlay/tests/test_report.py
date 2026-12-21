import unittest

from signup.importer import EmailTaken, RepoUnavailable, import_users_report
from tests.test_importer import MemRepo


class FlakyRepo(MemRepo):
    def add(self, user):
        if user["email"].startswith("down"):
            raise RepoUnavailable("secret dsn")
        if user["email"].startswith("taken"):
            raise EmailTaken(user["email"])
        return super().add(user)


class Report(unittest.TestCase):
    def test_every_row_gets_a_result_in_order(self):
        rows = [{"email": "a@x.io"}, {"email": "bad"}, {"email": "down@x.io"}, {"email": "taken@x.io"}, {"email": "A@x.io "}, 7, {"email": "c@x.io", "name": "C"}]
        got = import_users_report(rows, FlakyRepo())
        self.assertEqual([r["status"] for r in got], ["ok", "error", "error", "error", "error", "error", "ok"])
        self.assertEqual([r.get("code") for r in got], [None, "invalid_email", "store_failed", "already_exists", "duplicate", "invalid_row", None])
        self.assertEqual([r["index"] for r in got], list(range(7)))

    def test_a_failed_row_is_not_a_duplicate_base(self):
        r = FlakyRepo()
        got = import_users_report([{"email": "down@x.io"}, {"email": "down@x.io"}], r)
        self.assertEqual([x["code"] for x in got], ["store_failed", "store_failed"])

    def test_base_exceptions_propagate(self):
        class Stop(MemRepo):
            def add(self, user):
                raise KeyboardInterrupt
        with self.assertRaises(KeyboardInterrupt):
            import_users_report([{"email": "a@x.io"}], Stop())


if __name__ == "__main__":
    unittest.main()
