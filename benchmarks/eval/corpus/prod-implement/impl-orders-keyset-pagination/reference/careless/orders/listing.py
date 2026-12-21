"""Listing endpoint logic for orders, newest first."""
import base64
import json


class InvalidLimit(ValueError):
    pass


class InvalidCursor(ValueError):
    pass


def list_orders(repo, limit=None, cursor=None):
    limit = 20 if limit is None else limit
    if limit < 1 or limit > 100:
        raise InvalidLimit("bad limit")
    after = None
    if cursor is not None:
        after = tuple(json.loads(base64.urlsafe_b64decode(cursor)))
    rows = repo.fetch(after=after, limit=limit)
    nxt = None
    if len(rows) == limit:
        last = rows[-1]
        nxt = base64.urlsafe_b64encode(json.dumps([last["created_at"], last["id"]]).encode()).decode()
    return {"items": rows, "next_cursor": nxt}
