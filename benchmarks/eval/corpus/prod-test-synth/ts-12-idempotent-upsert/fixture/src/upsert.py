"""Versioned upsert with request-id idempotence."""


class Conflict(Exception):
    pass


class Store:
    def __init__(self):
        self._rows = {}
        self._seen = {}

    def upsert(self, key, value, version, request_id):
        if request_id in self._seen:
            return self._seen[request_id]
        if not isinstance(version, int) or isinstance(version, bool) or version < 1:
            raise ValueError("bad version")
        cur = self._rows.get(key)
        if cur is None:
            out = "created"
            self._rows[key] = (value, version)
        elif version > cur[1]:
            out = "updated"
            self._rows[key] = (value, version)
        elif version == cur[1]:
            if cur[0] != value:
                raise Conflict(key)
            out = "unchanged"
        else:
            out = "stale"
        self._seen[request_id] = out
        return out

    def get(self, key):
        return self._rows.get(key)
