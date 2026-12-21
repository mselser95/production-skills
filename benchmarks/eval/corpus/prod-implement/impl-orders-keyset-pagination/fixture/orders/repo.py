"""In-memory stand-in for the orders table (the real one is Postgres)."""


class OrderRepo:
    def __init__(self, rows=()):
        self._rows = [dict(r) for r in rows]

    def add(self, row):
        self._rows.append(dict(row))

    def _sorted(self):
        return sorted(self._rows, key=lambda r: (r["created_at"], r["id"]), reverse=True)

    def slice(self, offset, limit):
        """Rows [offset, offset+limit) of the newest-first list."""
        return self._sorted()[offset:offset + limit]

    def fetch(self, after=None, limit=20):
        """Rows strictly after the key `after` = (created_at, id) in newest-first order, at most `limit`."""
        rows = self._sorted()
        if after is not None:
            rows = [r for r in rows if (r["created_at"], r["id"]) < tuple(after)]
        return rows[:limit]
