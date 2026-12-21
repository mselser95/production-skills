import unittest

from docstore.api import put_document
from docstore.store import Store


class PutCreates(unittest.TestCase):
    def test_create_returns_201_and_etag(self):
        s = Store()
        status, headers, payload = put_document(s, "d1", {"a": 1}, {})
        self.assertEqual((status, headers["ETag"], payload), (201, '"1"', {"id": "d1", "version": 1}))
        self.assertEqual(s.get("d1")["body"], {"a": 1})


if __name__ == "__main__":
    unittest.main()
