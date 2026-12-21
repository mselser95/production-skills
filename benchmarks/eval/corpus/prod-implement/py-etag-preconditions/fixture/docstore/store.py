"""An in-memory document store. Every document carries an integer version, 1 at creation."""


class NotFound(KeyError):
    pass


class Store:
    def __init__(self):
        self._docs = {}   # id -> {"body": ..., "version": int}

    def exists(self, doc_id):
        return doc_id in self._docs

    def create(self, doc_id, body):
        self._docs[doc_id] = {"body": body, "version": 1}
        return {"id": doc_id, "body": body, "version": 1}

    def get(self, doc_id):
        try:
            d = self._docs[doc_id]
        except KeyError:
            raise NotFound(doc_id) from None
        return {"id": doc_id, "body": d["body"], "version": d["version"]}

    def replace(self, doc_id, body):
        d = self._docs[doc_id]
        d["body"] = body
        d["version"] += 1
        return self.get(doc_id)
