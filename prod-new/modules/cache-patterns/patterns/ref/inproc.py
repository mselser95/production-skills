"""inproc.py -- an in-process cache: a bounded map inside ONE process, with a loader. Contract: ../contracts/in_process.md.
Vectors: ../vectors/in_process.json (shape in ../vectors/SCHEMA.md).

Pure and deterministic: the clock only moves by `tick` (or `ms` of a step), concurrency is an explicit schedule of steps
(start_get, complete_load) and never a thread, nothing sleeps or touches a network. A "fleet" is several caches (nodes) that share an
origin and nothing else: an invalidation is a message that may be lost.
"""
import copy as _copy

from .core import Clock, ConfigError, SchemaError

DEFAULTS = {"max_weight": None, "weigher": "one", "ttl_ms": None, "expiry": "after_write", "max_age_ms": None, "negative_ttl_ms": None,
            "max_negative_entries": None, "cache_failures": False, "fill_fence": "generation", "normalize": "identity", "max_key_len": None, "copy": "on_read",
            "nodes": ["n0"]}
REQUIRED = ("max_entries",)
COUNTERS = ("hits", "misses", "loads", "load_failures", "joined", "rejected", "bypassed", "negative_hits", "evictions_capacity",
            "evictions_expired", "evictions_explicit", "fill_refused")
GAUGES = ("size", "weight", "negative_entries", "fence_entries")


class Node:
    """One process's cache. `entries` is in recency order: the first key is the least recently used."""

    def __init__(self, clock, cfg):
        self.clock, self.cfg = clock, cfg
        self.entries, self.inflight = {}, {}  # inflight: key -> loads in flight, oldest first; a detached one is fenced
        self.m = {c: 0 for c in COUNTERS}

    # ---- helpers
    def weigh(self, value):
        return len(value) if self.cfg["weigher"] == "length" and isinstance(value, str) else 1

    def total_weight(self):
        return sum(e["weight"] for e in self.entries.values())

    def negatives(self):
        return [k for k, e in self.entries.items() if e["neg"]]

    def _expired(self, e):
        return e["exp"] is not None and self.clock.ms >= e["exp"]

    def _drop(self, key, cause):
        del self.entries[key]
        self.m["evictions_" + cause] += 1

    def _out(self, value):
        return _copy.deepcopy(value) if self.cfg["copy"] == "on_read" else value

    # ---- map
    def lookup(self, key):
        e = self.entries.get(key)
        if e is None:
            return None
        if self._expired(e):
            self._drop(key, "expired")
            return None
        del self.entries[key]
        self.entries[key] = e  # most recently used
        if self.cfg["expiry"] == "after_access" and not e["neg"]:
            e["exp"] = min(self.clock.ms + self.cfg["ttl_ms"], e["written"] + self.cfg["max_age_ms"])
        return e

    def sweep(self):
        for k in [k for k, e in self.entries.items() if self._expired(e)]:
            self._drop(k, "expired")

    def store(self, key, value, neg=None):
        weight = 0 if neg else self.weigh(value)
        if not neg and self.cfg["max_weight"] is not None and weight > self.cfg["max_weight"]:
            self.m["rejected"] += 1
            return
        if neg:
            ttl = self.cfg["negative_ttl_ms"]
        else:
            ttl = self.cfg["ttl_ms"]
        self.entries.pop(key, None)
        self.entries[key] = {"value": _copy.deepcopy(value) if self.cfg["copy"] == "on_read" else value, "weight": weight,
                             "written": self.clock.ms, "exp": None if ttl is None else self.clock.ms + ttl, "neg": neg}
        while neg and len(self.negatives()) > self.cfg["max_negative_entries"]:
            self._drop(self.negatives()[0], "capacity")
        if self._over():
            self.sweep()
        while self._over():
            self._drop(next(iter(self.entries)), "capacity")

    def _over(self):
        mw = self.cfg["max_weight"]
        return len(self.entries) > self.cfg["max_entries"] or (mw is not None and self.total_weight() > mw)

    def invalidate(self, key):
        if self.cfg["fill_fence"] == "generation":
            for f in self.inflight.get(key, []):
                f["detached"] = True  # a load that started before this must not fill, and nobody arriving later may join it
        if key in self.entries:
            self._drop(key, "explicit")

    def snapshot(self):
        m = dict(self.m, size=len(self.entries), weight=self.total_weight(), negative_entries=len(self.negatives()),
                 fence_entries=sum(1 for fl in self.inflight.values() for f in fl if f["detached"]))
        return {"keys": sorted(self.entries), "order": list(self.entries), "size": m["size"], "weight": m["weight"],
                "negatives": m["negative_entries"], "inflight": sorted(self.inflight), "metrics": m}


class InProcessCache:
    def __init__(self, clock, origin, cfg):
        self.clock, self.origin, self.cfg = clock, origin, cfg
        self.nodes = {n: Node(clock, cfg) for n in cfg["nodes"]}
        self.results = {}
        self.fail_loads = 0
        self.drop_broadcasts = 0

    def key_of(self, raw):
        return raw.strip().lower() if self.cfg["normalize"] == "trim_lower" else raw

    def start_get(self, node, caller, raw):
        n, key = self.nodes[node], self.key_of(raw)
        too_long = self.cfg["max_key_len"] is not None and len(key) > self.cfg["max_key_len"]
        e = None if too_long else n.lookup(key)
        if e is not None:
            n.m["hits"] += 1
            if e["neg"]:
                n.m["negative_hits"] += 1
                self.results[caller] = {"value": None, "source": "negative", "error": "load-failed" if e["neg"] == "failure" else None}
            else:
                self.results[caller] = {"value": n._out(e["value"]), "source": "hit", "error": None}
            return
        n.m["misses"] += 1
        self.results[caller] = {"value": None, "source": "pending", "error": None}
        flights = n.inflight.get(key, [])
        if flights and not flights[-1]["detached"]:
            flights[-1]["waiters"].append(caller)
            n.m["joined"] += 1
            return
        n.inflight.setdefault(key, []).append({"leader": caller, "waiters": [], "bypass": too_long, "value": self.origin.get(key), "detached": False})
        n.m["loads"] += 1

    def complete_load(self, node, raw, fail, nth=0):
        n, key = self.nodes[node], self.key_of(raw)
        flights = n.inflight.get(key, [])
        if nth >= len(flights):
            raise SchemaError("no load is in flight for %r on %s" % (raw, node))
        flight = flights.pop(nth)
        if not flights:
            del n.inflight[key]
        if flight["bypass"]:
            n.m["bypassed"] += 1
        fenced = self.cfg["fill_fence"] == "generation" and flight["detached"]
        failed = fail or self.fail_loads > 0
        if not fail and self.fail_loads > 0:
            self.fail_loads -= 1
        value = None if failed else flight["value"]
        would_store = self.cfg["cache_failures"] if failed else (value is not None or self.cfg["negative_ttl_ms"] is not None)
        if fenced:
            if would_store and not flight["bypass"]:
                n.m["fill_refused"] += 1  # counted only when the fence stopped a store that would have happened
            flight["bypass"] = True  # the callers still get what they loaded; nothing is stored
        if failed:
            n.m["load_failures"] += 1
            if self.cfg["cache_failures"] and not flight["bypass"]:
                n.store(key, None, neg="failure")
        elif value is None:
            if self.cfg["negative_ttl_ms"] is not None and not flight["bypass"]:
                n.store(key, None, neg="notfound")
        elif not flight["bypass"]:
            n.store(key, value)
        for who, role in [(flight["leader"], "loaded")] + [(w, "joined") for w in flight["waiters"]]:
            if failed:
                self.results[who] = {"value": None, "source": "error", "error": "load-failed"}
            else:
                self.results[who] = {"value": n._out(value), "source": role, "error": None}

    def invalidate(self, node, raw, broadcast):
        key = self.key_of(raw)
        self.nodes[node].invalidate(key)
        if broadcast:
            if self.drop_broadcasts > 0:
                self.drop_broadcasts -= 1
                return
            for name, peer in self.nodes.items():
                if name != node:
                    peer.invalidate(key)

    def _get(self, node, caller, key):
        self.start_get(node, caller, key)
        if self.results[caller]["source"] == "pending":
            self.complete_load(node, key, False)


def build_config(raw):
    for k in raw:
        if k not in DEFAULTS and k not in REQUIRED:
            raise SchemaError("unknown config key %r" % k)
    for k in REQUIRED:
        if k not in raw:
            raise SchemaError("missing config key %r" % k)
    cfg = dict(DEFAULTS)
    cfg.update(raw)
    for k, ok in (("weigher", ("one", "length")), ("expiry", ("after_write", "after_access")), ("normalize", ("identity", "trim_lower")),
                  ("copy", ("on_read", "none"))):
        if cfg[k] not in ok:
            raise ConfigError("%s must be one of %s" % (k, ", ".join(ok)))
    if not isinstance(cfg["max_entries"], int) or cfg["max_entries"] < 1:
        raise ConfigError("max_entries must be a positive integer: an unbounded in-process cache is refused")
    if cfg["expiry"] == "after_access" and (cfg["ttl_ms"] is None or cfg["max_age_ms"] is None):
        raise ConfigError("expire-after-access needs ttl_ms and an absolute max_age_ms: a sliding entry that is read often would never expire")
    if cfg["negative_ttl_ms"] is not None and cfg["max_negative_entries"] is None:
        raise ConfigError("negative caching needs max_negative_entries: absent keys come from user input and are not bounded by the key space")
    if cfg["fill_fence"] not in ("generation", "none"):
        raise ConfigError("fill_fence must be one of generation, none")
    if cfg["fill_fence"] == "none" and cfg["ttl_ms"] is None:
        raise ConfigError("without the fill fence a stale fill is bounded only by ttl_ms: ttl_ms is required")
    if cfg["cache_failures"] and cfg["negative_ttl_ms"] is None:
        raise ConfigError("caching a failure is negative caching: it needs negative_ttl_ms")
    return cfg


def simulate(vec):
    """Play one vector -> {results, nodes}. Raises SchemaError for a malformed script, ConfigError for a refused config."""
    cfg = build_config(vec["config"])
    clock = Clock()
    origin = _copy.deepcopy((vec.get("origin") or {}).get("rows", {}))
    cache = InProcessCache(clock, origin, cfg)
    for s in vec.get("steps", []):
        op = s["op"]
        node = s.get("node", cfg["nodes"][0])
        if node not in cache.nodes:
            raise SchemaError("unknown node %r" % node)
        if op == "tick":
            clock.tick(s["ms"])
        elif op == "get":
            cache._get(node, s["as"], s["key"])
        elif op == "start_get":
            cache.start_get(node, s["caller"], s["key"])
        elif op == "complete_load":
            cache.complete_load(node, s["key"], s.get("fail", False), s.get("nth", 0))
        elif op == "origin_set":
            if s["value"] is None:
                origin.pop(s["key"], None)
            else:
                origin[s["key"]] = s["value"]
        elif op == "write":
            origin[s["key"]] = s["value"]
            if "between" in s:  # a reader that arrives after the commit and before the invalidation
                cache.start_get(node, s["between"], s["key"])
            cache.invalidate(node, s["key"], s.get("broadcast", False))
        elif op == "invalidate":
            cache.invalidate(node, s["key"], s.get("broadcast", False))
        elif op == "sweep":
            cache.nodes[node].sweep()
        elif op == "fault":
            if s["on"] == "load":
                cache.fail_loads += s.get("times", 1)
            else:
                cache.drop_broadcasts += s.get("times", 1)
        elif op == "mutate_result":
            cache.results[s["label"]]["value"].update(s["set"])
    return {"results": cache.results, "nodes": {name: n.snapshot() for name, n in cache.nodes.items()}}
