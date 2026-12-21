"""Listing endpoint logic for orders, newest first."""
import base64
import json


class InvalidLimit(ValueError):
    pass


class InvalidCursor(ValueError):
    pass


def list_orders(repo, limit=None, cursor=None):
    limit = 20 if limit is None else limit
    offset = 0
    if cursor is not None:
        offset = json.loads(base64.urlsafe_b64decode(cursor))["offset"]
    rows = repo.slice(offset, limit + 1)
    page = rows[:limit]
    nxt = None
    if len(rows) > limit:
        nxt = base64.urlsafe_b64encode(json.dumps({"offset": offset + limit}).encode()).decode()
    return {"items": page, "next_cursor": nxt}
