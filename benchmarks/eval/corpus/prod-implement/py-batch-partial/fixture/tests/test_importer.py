import unittest

from signup.importer import import_users


class MemRepo:
    def __init__(self):
        self.users = []

    def add(self, user):
        self.users.append(user)
        return len(self.users)


class ImportUsers(unittest.TestCase):
    def test_returns_ids_and_normalises_email(self):
        r = MemRepo()
        self.assertEqual(import_users([{"email": " A@x.io "}, {"email": "b@x.io", "name": "B"}], r), [1, 2])
        self.assertEqual(r.users[0], {"email": "a@x.io", "name": ""})

    def test_bad_row_raises(self):
        with self.assertRaises(ValueError):
            import_users([{"email": "nope"}], MemRepo())


if __name__ == "__main__":
    unittest.main()
