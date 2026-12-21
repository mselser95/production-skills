"""Listing endpoint logic for orders, newest first."""
import base64
import json


class InvalidLimit(ValueError):
    pass


class InvalidCursor(ValueError):
    pass


DEFAULT_LIMIT = 20
MAX_LIMIT = 100


def _encode(row):
    return base64.urlsafe_b64encode(json.dumps([row["created_at"], row["id"]]).encode()).decode()


def _decode(cursor):
    try:
        if not isinstance(cursor, str):
            raise TypeError("cursor must be a string")
        key = json.loads(base64.urlsafe_b64decode(cursor.encode("ascii")))
        if not (isinstance(key, list) and len(key) == 2 and all(type(x) is int for x in key)):
            raise ValueError("bad shape")
        return (key[0], key[1])
    except Exception as exc:
        raise InvalidCursor("invalid cursor") from exc


def list_orders(repo, limit=None, cursor=None):
    if limit is None:
        limit = DEFAULT_LIMIT
    if type(limit) is not int or not 1 <= limit <= MAX_LIMIT:
        raise InvalidLimit("limit must be an int between 1 and %d" % MAX_LIMIT)
    after = _decode(cursor) if cursor is not None else None
    rows = repo.fetch(after=after, limit=limit + 1)
    page = rows[:limit]
    return {"items": page, "next_cursor": _encode(page[-1]) if len(rows) > limit else None}
