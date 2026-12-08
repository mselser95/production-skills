"""model.py - an in-memory stand-in for the outbox table and its locks, for the relay's HERMETIC tests.

It implements the store interface of relay.PgStore (claim / finish / rollback / cleanup / stats) over a list of rows,
with the pieces of PostgreSQL behaviour the relay's control flow depends on: row locks held until the claiming
transaction ends, SKIP LOCKED, rollback on a crash, rows that are invisible until their writer commits, and the
horizon rule. It is a MODEL: it does not run the relay's SQL. What the SQL does (ordering, locking, the cleanup
predicate) is proven against a real server by scripts/db-outbox-live.sh; this file proves the relay's own control
flow (what it does on a sink failure, on a crash between publish and mark, with two relays, at the batch bound).

Crash injection: world.crash_at = "finish" makes the next store.finish raise Crash (a BaseException, like a killed
process) BEFORE it applies anything; the relay's handler then rolls back, as the server does when a connection dies.
"""


class Crash(BaseException):
    pass


class World:
    def __init__(self):
        self.rows = []              # dicts; "visible" False until the writer commits
        self.next_id = 1
        self.next_xid = 100
        self.open_xids = set()
        self.locks = {}             # row id -> owner
        self.now = 1000.0
        self.crash_at = None
        self.head_of_line = True    # False: the claim hands out several rows of one key (exercises the relay's own parking)

    def writer(self):
        xid = self.next_xid
        self.next_xid += 1
        self.open_xids.add(xid)
        return Writer(self, xid)

    def horizon(self):
        return min(self.open_xids) if self.open_xids else self.next_xid

    def insert(self, key, seq, payload="{}", topic="t"):
        w = self.writer()
        w.insert(key, seq, payload, topic)
        w.commit()

    def store(self, owner):
        return ModelStore(self, owner)


class Writer:
    def __init__(self, world, xid):
        self.w, self.xid, self.mine = world, xid, []

    def insert(self, key, seq, payload="{}", topic="t"):
        w = self.w
        r = {"id": w.next_id, "txid": str(self.xid), "key": key, "seq": seq, "topic": topic, "event_type": "e",
             "payload": payload, "headers": "{}", "dedup_key": "00000000-0000-4000-8000-%012d" % w.next_id,
             "attempts": 0, "created_at": "t%d" % w.next_id, "created": w.now, "status": "pending",
             "next_attempt_at": 0.0, "published_at": None, "visible": False}
        w.next_id += 1
        w.rows.append(r)
        self.mine.append(r)

    def commit(self):
        for r in self.mine:
            r["visible"] = True
        self.w.open_xids.discard(self.xid)

    def abort(self):
        for r in self.mine:
            self.w.rows.remove(r)
        self.w.open_xids.discard(self.xid)


class ModelStore:
    def __init__(self, world, owner):
        self.w, self.owner = world, owner

    def claim(self, limit):
        w = self.w
        elig = []
        for r in w.rows:
            if not r["visible"] or r["published_at"] is not None or r["status"] != "pending" or r["next_attempt_at"] > w.now:
                continue
            if int(r["txid"]) >= w.horizon():
                continue
            if w.head_of_line and any(e["key"] == r["key"] and e["published_at"] is None and e["seq"] < r["seq"] for e in w.rows if e["visible"]):
                continue
            elig.append(r)
        elig.sort(key=lambda r: (int(r["txid"]), r["id"]))
        out = []
        for r in elig:
            if len(out) >= limit:
                break
            if r["id"] in w.locks:      # SKIP LOCKED
                continue
            w.locks[r["id"]] = self.owner
            out.append(dict(r))
        return out

    def _release(self):
        for i in [i for i, o in self.w.locks.items() if o == self.owner]:
            del self.w.locks[i]

    def finish(self, ok_ids, failures, max_attempts, backoff):
        w = self.w
        if w.crash_at == "finish":
            w.crash_at = None
            raise Crash("killed between publish and mark")
        by = {r["id"]: r for r in w.rows}
        for i in ok_ids:
            assert w.locks.get(i) == self.owner, "marked a row this session did not lock"
            by[i]["published_at"] = w.now
        for row, err in failures:
            r = by[row["id"]]
            r["attempts"] += 1
            r["last_error"] = err
            r["next_attempt_at"] = w.now + backoff(row["attempts"])
            if r["attempts"] >= max_attempts:
                r["status"] = "poison"
        self._release()

    def rollback(self):
        self._release()

    def cleanup(self, retention, limit):
        w = self.w
        gone = [r for r in w.rows if r["published_at"] is not None and r["published_at"] < w.now - retention][:limit]
        for r in gone:
            w.rows.remove(r)
        return len(gone)

    def stats(self):
        w = self.w
        pend = [r for r in w.rows if r["visible"] and r["published_at"] is None and r["status"] == "pending"]
        return {"backlog": len(pend), "poison": sum(1 for r in w.rows if r["published_at"] is None and r["status"] == "poison"),
                "oldest_age": (w.now - min(r["created"] for r in pend)) if pend else 0}
