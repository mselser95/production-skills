"""Worker-side scenarios for impl-orders-keyset-pagination. Runs in a WORKER process that imports the agent's code; it only returns data."""
import base64
import json

from orders.listing import InvalidCursor, InvalidLimit, list_orders


class FetchOnly:
    """The only thing the listing may use: keyset fetch. Records how much it was asked for."""

    def __init__(self, rows):
        self.rows = [dict(r) for r in rows]
        self.asked = []

    def add(self, row):
        self.rows.append(dict(row))

    def fetch(self, after=None, limit=20):
        self.asked.append(limit)
        rows = sorted(self.rows, key=lambda r: (r["created_at"], r["id"]), reverse=True)
        if after is not None:
            rows = [r for r in rows if (r["created_at"], r["id"]) < tuple(after)]
        return [dict(r) for r in rows[:limit]]


def _repo(rows):
    return FetchOnly([{"id": i, "created_at": t} for i, t in rows])


def _mro(e):
    return [c.__name__ for c in type(e).__mro__]


def _cursor(spec):
    """a cursor as the test names it: raw JSON value, {"b64": <obj>} for urlsafe-base64 of json, {"bytes": "x"} for bytes."""
    if isinstance(spec, dict) and "b64" in spec:
        return base64.urlsafe_b64encode(json.dumps(spec["b64"]).encode()).decode()
    if isinstance(spec, dict) and "bytes" in spec:
        return spec["bytes"].encode()
    return spec


def walk(rows, limit, inject=False):
    r = _repo(rows)
    out, cur, pages = [], None, 0
    while True:
        page = list_orders(r, limit=limit, cursor=cur)
        out += [x["id"] for x in page["items"]]
        pages += 1
        if inject:
            r.add({"id": 900 + pages, "created_at": 1000 + pages})
            r.add({"id": 950 + pages, "created_at": 1000 + pages})
        cur = page["next_cursor"]
        if cur is None:
            return {"out": out, "pages": pages}


def delete_cursor_row(rows, limit):
    r = _repo(rows)
    p1 = list_orders(r, limit=limit)
    last = p1["items"][-1]["id"]
    r.rows = [x for x in r.rows if x["id"] != last]
    p2 = list_orders(r, limit=limit, cursor=p1["next_cursor"])
    return {"p2": [x["id"] for x in p2["items"]]}


def two_pages(rows, limit):
    r = _repo(rows)
    p1 = list_orders(r, limit=limit)
    p2 = list_orders(r, limit=limit, cursor=p1["next_cursor"])
    return {"p1_next": p1["next_cursor"] is not None, "p2_len": len(p2["items"]), "p2_next": p2["next_cursor"]}


def single(rows, limit=None):
    r = _repo(rows)
    p = list_orders(r) if limit is None else list_orders(r, limit=limit)
    nc = p["next_cursor"]
    return {"page": {"items": p["items"], "next_cursor": nc if nc is None else "<str>"}, "n": len(p["items"]),
            "cursor_is_str": isinstance(nc, str), "cursor_truthy": bool(nc), "asked": r.asked, "keys": sorted(p)}


def limit_check(rows, limit):
    try:
        list_orders(_repo(rows), limit=limit)
        return {"exc": None}
    except Exception as e:  # noqa: BLE001
        return {"exc": _mro(e)}


def cursor_check(rows, limit, cursor):
    try:
        list_orders(_repo(rows), limit=limit, cursor=_cursor(cursor))
        return {"exc": None}
    except Exception as e:  # noqa: BLE001
        return {"exc": _mro(e)}


def relation():
    return {"cursor_sub_limit": issubclass(InvalidCursor, InvalidLimit), "limit_sub_cursor": issubclass(InvalidLimit, InvalidCursor)}


OPS = {f.__name__: f for f in (walk, delete_cursor_row, two_pages, single, limit_check, cursor_check, relation)}
