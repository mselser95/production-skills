"""matview.py -- a materialized view kept as a cache: a derived table filled by refresh, not on a miss. Contract:
../contracts/materialized_view.md. Vectors: ../vectors/materialized_view.json (shape in ../vectors/SCHEMA.md).

Pure and deterministic: time is a millisecond counter that only `tick` and a read that waits move; no thread, no sleep, no database.
The SOURCE is a table plus a change log. A transaction takes its log position when it BEGINS and the entry becomes visible when it
COMMITS, so positions become visible out of order: that is the horizon problem an outbox has, and the reason a refresh may only
advance its watermark to just below the oldest open transaction. A refresh is two steps (start = take the snapshot and the work,
finish = swap), so a reader can be scripted between them.
"""
from .core import Clock, ConfigError, SchemaError

DEFAULTS = {"cursor": "horizon", "exclusion": "lock", "view": "rows", "aggregate": None, "period_ms": 1000, "duration_ms": 100,
            "auto_refresh": False, "wait_fallback": "source", "poll_ms": 10}
REQUIRED = ("mode",)
AGGREGATES = ("sum", "count", "min", "max", "count_distinct")
METRICS = ("refreshes_ok", "refresh_failures", "refresh_skipped", "refresh_discarded", "consecutive_failures", "last_success_ms",
           "last_rows_changed", "last_duration_ms", "as_of_age_ms", "stale_alert", "alert_after_ms", "source_scans", "fallbacks",
           "rows_changed_total")


def fold(rows, kind):
    """The aggregate of a dict of rows (None when there is none to take a min or max of)."""
    vals = [v for v in rows.values() if v is not None]
    if kind == "sum":
        return sum(vals)
    if kind == "count":
        return len(vals)
    if kind == "count_distinct":
        return len(set(vals))
    if not vals:
        return None
    return min(vals) if kind == "min" else max(vals)


class Source:
    """The database: current rows plus the committed change log (in COMMIT order; ids are in BEGIN order)."""

    def __init__(self, clock, rows):
        self.clock, self.initial, self.rows = clock, dict(rows), dict(rows)
        self.rowver = {k: 0 for k in rows}
        self.log, self.open, self.next_id, self.scans = [], {}, 1, 0

    def begin(self, tx, writes):
        if tx in self.open:
            raise SchemaError("transaction %r is already open" % tx)
        held = {k for t in self.open.values() for k in t["writes"]}
        if held & set(writes):
            raise SchemaError("two open transactions write one key: the second would wait for the first's row lock")
        self.open[tx] = {"id": self.next_id, "writes": dict(writes)}
        self.next_id += 1

    def commit(self, tx):
        if tx not in self.open:
            raise SchemaError("transaction %r is not open" % tx)
        t = self.open.pop(tx)
        entry = {"id": t["id"], "ts": self.clock.ms, "writes": t["writes"], "before": {k: self.rows.get(k) for k in t["writes"]}}
        for k, v in t["writes"].items():
            if v is None:
                self.rows.pop(k, None)
            else:
                self.rows[k] = v
            self.rowver[k] = t["id"]
        self.log.append(entry)
        return t["id"]

    def abort(self, tx):
        if tx not in self.open:
            raise SchemaError("transaction %r is not open" % tx)
        del self.open[tx]

    def horizon(self):
        """Everything at or below this position is decided: committed or rolled back."""
        return min(t["id"] for t in self.open.values()) - 1 if self.open else self.next_id - 1

    def max_committed(self):
        return max((e["id"] for e in self.log), default=0)

    def at(self, upto):
        """The rows as of log position `upto` (a scan of the source: counted)."""
        self.scans += 1
        rows = dict(self.initial)
        for e in sorted(self.log, key=lambda e: e["id"]):
            if e["id"] <= upto:
                for k, v in e["writes"].items():
                    if v is None:
                        rows.pop(k, None)
                    else:
                        rows[k] = v
        return rows


class MaterializedView:
    def __init__(self, clock, source, cfg):
        self.clock, self.src, self.cfg = clock, source, cfg
        self.view, self.runs, self.lock = None, {}, None
        self.fail_refresh, self.next_start, self.fin_at = 0, 0, None
        self.m = {"refreshes_ok": 0, "refresh_failures": 0, "refresh_skipped": 0, "refresh_discarded": 0, "consecutive_failures": 0,
                  "last_success_ms": None, "last_rows_changed": 0, "last_duration_ms": None, "source_scans": 0, "fallbacks": 0,
                  "rows_changed_total": 0}
        self.alert_after = cfg["period_ms"] + cfg["duration_ms"]

    # ---- time
    def pump(self, upto):
        """Run the automatic refresher's events that are due at or before `upto`, moving the clock to each."""
        while self.cfg["auto_refresh"]:
            t = self.fin_at if self.fin_at is not None else self.next_start
            if t > upto:
                break
            if t > self.clock.ms:
                self.clock.ms = t
            if self.fin_at is not None:
                self.fin_at = None
                self.finish("auto")
            else:
                self.next_start += self.cfg["period_ms"]
                if self.start("auto") == "started":
                    self.fin_at = t + self.cfg["duration_ms"]

    def advance(self, ms):
        target = self.clock.ms + ms
        self.pump(target)
        self.clock.ms = target

    # ---- refresh
    def start(self, r, mode=None):
        mode = mode or self.cfg["mode"]
        if r in self.runs:
            raise SchemaError("refresher %r is already running" % r)
        if self.cfg["exclusion"] == "lock" and self.lock is not None:
            self.m["refresh_skipped"] += 1
            return "skipped"
        horizon = self.src.horizon() if self.cfg["cursor"] == "horizon" else self.src.max_committed()
        agg = self.cfg["view"] == "aggregate"
        run = {"horizon": horizon, "start": self.clock.ms, "i": 0, "changed": 0, "recompute": False, "work": [], "rows": {}, "agg": None}
        if mode == "full" or self.view is None:
            run["mode"] = "full"
            if agg:
                run["agg"] = fold(self.src.at(horizon), self.cfg["aggregate"])
            else:
                run["work"] = [(k, v, self.src.rowver[k]) for k, v in sorted(self.src.rows.items())]
        else:
            run["mode"] = "incremental"
            base = self.view
            run["rows"] = {k: list(row) for k, row in base["rows"].items()}
            run["agg"] = base["agg"]
            run["work"] = sorted((e for e in self.src.log if base["watermark"] < e["id"] <= horizon), key=lambda e: e["id"])
        self.runs[r] = run
        if self.cfg["exclusion"] == "lock":
            self.lock = r
        return "started"

    def _row(self, rows, k, v, ver):
        """Upsert one row under a version fence: an entry no newer than the row is ignored; a delete leaves a tombstone."""
        cur = rows.get(k)
        if cur is not None and cur[1] >= ver:
            return False
        rows[k] = [v, ver]
        return (cur[0] if cur else None) != v

    def _delta(self, run, entry):
        kind = self.cfg["aggregate"]
        for k, new in entry["writes"].items():
            old = entry["before"][k]
            if kind == "sum":
                run["agg"] += (new or 0) - (old or 0)
            elif kind == "count":
                run["agg"] += (new is not None) - (old is not None)
            elif kind in ("min", "max"):
                better = (lambda a, b: a < b) if kind == "min" else (lambda a, b: a > b)
                if new is not None and (run["agg"] is None or better(new, run["agg"])):
                    run["agg"] = new
                elif old is not None and old == run["agg"] and new != old:
                    run["recompute"] = True
            elif new != old:
                run["recompute"] = True

    def _apply(self, run, item):
        if run["mode"] == "full":
            k, v, ver = item
            run["rows"][k] = [v, ver]
            run["changed"] += 1
        elif self.cfg["view"] == "aggregate":
            self._delta(run, item)
            run["changed"] += 1
        else:
            for k, v in item["writes"].items():
                if self._row(run["rows"], k, v, item["id"]):
                    run["changed"] += 1

    def step(self, r, n):
        run = self.runs.get(r)
        if run is None:
            raise SchemaError("refresher %r is not running" % r)
        for _ in range(n):
            if run["i"] < len(run["work"]):
                self._apply(run, run["work"][run["i"]])
                run["i"] += 1

    def _release(self, r):
        self.runs.pop(r)
        if self.lock == r:
            self.lock = None

    def abandon(self, r):
        if r not in self.runs:
            raise SchemaError("refresher %r is not running" % r)
        self._release(r)

    def finish(self, r):
        run = self.runs.get(r)
        if run is None:
            raise SchemaError("refresher %r is not running" % r)
        if self.fail_refresh > 0:
            self.fail_refresh -= 1
            self._release(r)
            self.m["refresh_failures"] += 1
            self.m["consecutive_failures"] += 1
            return "failed"
        while run["i"] < len(run["work"]):
            self._apply(run, run["work"][run["i"]])
            run["i"] += 1
        self._release(r)
        if run["recompute"]:
            run["agg"] = fold(self.src.at(run["horizon"]), self.cfg["aggregate"])
        if self.cfg["exclusion"] == "monotonic" and self.view is not None and self.view["watermark"] > run["horizon"]:
            self.m["refresh_discarded"] += 1
            return "discarded"
        unapplied = [e["ts"] for e in self.src.log if e["id"] > run["horizon"]]
        self.view = {"rows": run["rows"], "agg": run["agg"], "watermark": run["horizon"], "as_of": min([run["start"]] + unapplied)}
        self.m["refreshes_ok"] += 1
        self.m["consecutive_failures"] = 0
        self.m["last_success_ms"] = self.clock.ms
        self.m["last_duration_ms"] = self.clock.ms - run["start"]
        self.m["last_rows_changed"] = run["changed"]
        self.m["rows_changed_total"] += run["changed"]
        return "ok"

    def redeliver(self, ids):
        """A duplicate or out-of-order delivery of log entries to the LIVE view: it must change nothing that is already applied."""
        if self.view is None:
            raise SchemaError("nothing is built yet")
        entries = [next(e for e in self.src.log if e["id"] == i) for i in ids]
        changed = 0
        if self.cfg["view"] == "aggregate":
            run = {"agg": self.view["agg"], "recompute": False}
            for e in entries:
                if e["id"] > self.view["watermark"]:
                    raise SchemaError("a delta redelivery can only name entries the watermark already covers")
                if e["id"] <= self.view["watermark"]:
                    continue
                self._delta(run, e)
                changed += 1
            self.view = dict(self.view, agg=run["agg"])
        else:
            rows = {k: list(row) for k, row in self.view["rows"].items()}
            for e in entries:
                for k, v in e["writes"].items():
                    if self._row(rows, k, v, e["id"]):
                        changed += 1
            self.view = dict(self.view, rows=rows)
        self.m["rows_changed_total"] += changed
        return {"rows_changed": changed}

    # ---- reads
    def read(self, key=None):
        if self.view is None:
            return {"value": None, "found": False, "error": "not-built", "source": "view", "watermark": None, "as_of_ms": None,
                    "age_ms": None, "stale_alert": False}
        v = self.view
        if self.cfg["view"] == "aggregate":
            value = v["agg"]
        else:
            row = v["rows"].get(key)
            value = None if row is None else row[0]
        age = self.clock.ms - v["as_of"]
        return {"value": value, "found": value is not None, "error": None, "source": "view", "watermark": v["watermark"],
                "as_of_ms": v["as_of"], "age_ms": age, "stale_alert": age > self.alert_after}

    def read_wait(self, key, position, timeout_ms):
        """Read-your-writes by waiting: serve the view once its watermark has reached `position`, else after the timeout fall back."""
        t0 = self.clock.ms
        deadline = t0 + timeout_ms
        while True:
            self.pump(self.clock.ms)
            if self.view is not None and self.view["watermark"] >= position:
                r = self.read(key)
                r["waited_ms"] = self.clock.ms - t0
                return r
            if self.clock.ms >= deadline:
                break
            self.advance(min(self.cfg["poll_ms"], deadline - self.clock.ms))
        self.m["fallbacks"] += 1
        waited = self.clock.ms - t0
        if self.cfg["wait_fallback"] == "error":
            return {"value": None, "found": False, "error": "stale-view", "source": "error", "waited_ms": waited}
        value = self.src.rows.get(key)
        return {"value": value, "found": value is not None, "error": None, "source": "source", "waited_ms": waited}

    def _get(self, key):
        return self.read(key)

    def observe(self):
        v = self.view
        age = None if v is None else self.clock.ms - v["as_of"]
        metrics = dict(self.m, as_of_age_ms=age, stale_alert=bool(age is not None and age > self.alert_after), alert_after_ms=self.alert_after)
        metrics["source_scans"] = self.src.scans
        if v is None:
            view = {"built": False}
        else:
            view = {"built": True, "watermark": v["watermark"], "as_of_ms": v["as_of"], "agg": v["agg"],
                    "rows": {k: row[0] for k, row in v["rows"].items() if row[0] is not None},
                    "tombstones": sum(1 for row in v["rows"].values() if row[0] is None)}
        return {"view": view, "source": {"rows": dict(self.src.rows), "open": sorted(self.src.open)}, "metrics": metrics}


def build_config(raw):
    for k in raw:
        if k not in DEFAULTS and k not in REQUIRED:
            raise SchemaError("unknown config key %r" % k)
    for k in REQUIRED:
        if k not in raw:
            raise SchemaError("missing config key %r" % k)
    cfg = dict(DEFAULTS)
    cfg.update(raw)
    for k, ok in (("mode", ("full", "incremental")), ("cursor", ("horizon", "naive")), ("exclusion", ("lock", "monotonic", "none")),
                  ("view", ("rows", "aggregate")), ("wait_fallback", ("source", "error"))):
        if cfg[k] not in ok:
            raise ConfigError("%s must be one of %s" % (k, ", ".join(ok)))
    if (cfg["view"] == "aggregate") != (cfg["aggregate"] is not None) or (cfg["aggregate"] is not None and cfg["aggregate"] not in AGGREGATES):
        raise ConfigError("an aggregate view names one of %s, a rows view names none" % ", ".join(AGGREGATES))
    if cfg["duration_ms"] >= cfg["period_ms"]:
        raise ConfigError("a refresh must finish before the next one is due: duration_ms < period_ms")
    return cfg


def simulate(vec):
    """Play one vector -> {results, view, source, metrics}. Raises SchemaError for a malformed script, ConfigError for a refused config."""
    cfg = build_config(vec["config"])
    clock = Clock()
    src = Source(clock, (vec.get("origin") or {}).get("rows", {}))
    mv = MaterializedView(clock, src, cfg)
    results = {}
    for s in vec.get("steps", []):
        mv.pump(clock.ms)
        op = s["op"]
        manual = op.startswith("refresh")
        if manual and cfg["auto_refresh"]:
            raise SchemaError("%s: an automatic refresher owns the schedule" % op)
        res = None
        if op == "tick":
            mv.advance(s["ms"])
        elif op == "begin":
            src.begin(s["tx"], s["writes"])
        elif op == "commit":
            pos = src.commit(s["tx"])
            res = {"position": pos, "ts": clock.ms}
        elif op == "abort":
            src.abort(s["tx"])
        elif op == "write":
            src.begin("_w", s["writes"])
            res = {"position": src.commit("_w"), "ts": clock.ms}
        elif op == "refresh_start":
            res = {"status": mv.start(s["r"], s.get("mode"))}
        elif op == "refresh_step":
            mv.step(s["r"], s["n"])
        elif op == "refresh_finish":
            res = {"status": mv.finish(s["r"])}
        elif op == "refresh_abandon":
            mv.abandon(s["r"])
        elif op == "fail_refresh":
            mv.fail_refresh += s.get("times", 1)
        elif op == "redeliver":
            res = mv.redeliver(s["ids"])
        elif op == "read":
            res = mv.read(s.get("key"))
        elif op == "read_wait":
            res = mv.read_wait(s["key"], s["position"], s["timeout_ms"])
        if "as" in s:
            results[s["as"]] = res
        mv.pump(clock.ms)
    obs = mv.observe()
    obs["results"] = results
    return obs
