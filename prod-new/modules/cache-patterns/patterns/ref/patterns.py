"""patterns.py -- the reference implementation of every cache pattern the contracts describe.

Each subject is a class with generator methods. A bare `yield` marks a POINT: the place where the contract lets another
caller run (the interleaving the vectors script). Anything between two points is atomic. A subject never sleeps: time moves
only when a vector says `tick` or when a simulated I/O (store latency, origin load latency, a poll) advances the clock.
The comment on a POINT line names what has happened and what has not.
"""
import math

from .http_cache import HttpSharedCache
from .inproc import InProcessCache
from .matview import MaterializedView
from .core import (Clock, ConfigError, Faults, FakeOrigin, FakeStore, OriginError, SchemaError, ScriptedRng, StoreError,
                   Task, finish, round_robin)


def res(value, source, error=None, waited_ms=0):
    return {"value": value, "source": source, "error": error, "waited_ms": waited_ms}


class Node:
    """One process: its own in-process state (L1, in-flight loads, background work). Shared: store, origin, bus."""

    def __init__(self, name):
        self.name = name
        self.l1 = {}
        self.inflight = {}
        self.refreshing = set()
        self.bg = []


class World:
    def __init__(self, vec):
        cfg = vec.get("config", {})
        self.clock = Clock()
        self.faults = Faults()
        self.rng = ScriptedRng(vec.get("rng", [0.5]))
        self.store = FakeStore(self.clock, self.faults, (vec.get("store") or {}).get("latency_ms", 0),
                               (vec.get("store") or {}).get("lease_ttl_ms", 10000))
        o = vec.get("origin") or {}
        self.origin = FakeOrigin(self.clock, self.faults, o.get("rows", {}), o.get("load_latency_ms", 0))
        self.cfg = cfg
        self.nodes = {}

    def node(self, name):
        if name not in self.nodes:
            self.nodes[name] = Node(name)
        return self.nodes[name]


class Subject:
    REQUIRED = ()   # configuration keys a vector must give
    OPTIONAL = ()   # configuration keys it may give; anything else is a typo and refused
    METRICS = ()    # counters this subject reports; `expect.metrics` may name only these (plus the extras observe() adds)

    def __init__(self, world, cfg):
        unknown, missing = sorted(set(cfg) - set(self.REQUIRED) - set(self.OPTIONAL)), sorted(set(self.REQUIRED) - set(cfg))
        if unknown or missing:
            raise SchemaError("config of %s: unknown key(s) %s, missing key(s) %s" % (type(self).__name__, unknown, missing))
        self.w, self.cfg = world, cfg
        self.store, self.origin, self.clock, self.rng = world.store, world.origin, world.clock, world.rng
        self.metrics = {}

    def m(self, name, n=1):
        self.metrics[name] = self.metrics.get(name, 0) + n

    def _guard(self, g):
        try:
            if hasattr(g, "send"):
                return (yield from g)
            return g
        except OriginError:
            return res(None, "error", error="origin")

    def get(self, node, key):
        return Task(self._guard(self._get(node, key)))

    def write(self, node, key, value):
        return Task(self._guard(self._write(node, key, value)))

    def _get(self, node, key):
        raise NotImplementedError("get")

    def _write(self, node, key, value):
        raise NotImplementedError("write")

    def _read(self, key):
        """A cache read that fails open: an unreachable store is a miss, never a failed request."""
        try:
            return self.store.get(key)
        except StoreError:
            self.m("store_error")
            return None

    def on_tick(self):
        return None

    def flush(self):
        raise NotImplementedError("flush")

    def drain(self):
        raise NotImplementedError("drain")

    def fill_many(self, count, prefix, value):
        raise NotImplementedError("fill_many")

    def crash(self, node):
        self.w.nodes.pop(node, None)

    def observe(self):
        return {name: self.metrics.get(name, 0) for name in self.METRICS}


class CacheAside(Subject):
    """Read: cache, else origin then fill (guarded). Write: commit to the origin, THEN delete the key; never set."""
    REQUIRED, OPTIONAL = ("ttl_ms",), ("guard",)
    METRICS = ("store_error", "fill_refused", "invalidate_failed", "lease_held")

    def __init__(self, world, cfg):
        super().__init__(world, cfg)
        self.ttl = cfg["ttl_ms"]
        self.guard = cfg.get("guard", "lease")
        if self.guard not in ("lease", "none"):
            raise ConfigError("guard must be lease or none")

    def _get(self, node, key):
        token = None
        try:
            if self.guard == "lease":
                state, val = self.store.lease_get(key)
                if state == "hit":
                    return res(val, "hit")
                token = val  # None when another reader holds the lease: this reader serves from the origin and does not fill
                if state == "held":
                    self.m("lease_held")
            else:
                val = self.store.get(key)
                if val is not None:
                    return res(val, "hit")
        except StoreError:
            self.m("store_error")
        value, _ver = self.origin.load(key)
        yield  # POINT: the reader holds the origin's answer and has not filled the cache yet
        if value is None:
            return res(None, "origin-notfound")
        self._fill(key, value, token)
        return res(value, "origin")

    def _fill(self, key, value, token):
        try:
            if self.guard == "lease":
                if token is not None and not self.store.set_with_lease(key, value, token, self.ttl): self.m("fill_refused")
            else:
                self.store.set(key, value, self.ttl)
        except StoreError:
            self.m("store_error")

    def _write(self, node, key, value):
        self.origin.commit(key, value)  # a failed commit invalidates nothing
        yield  # POINT: committed to the origin, the cache not yet invalidated
        self._invalidate(key)
        return res(value, "committed")

    def _invalidate(self, key):
        try:
            self.store.delete(key)
        except StoreError:
            self.m("invalidate_failed")  # the TTL is the remaining bound


class ReadThrough(Subject):
    """The cache layer owns the loader. Errors propagate and are never stored; a cache outage never fails a read.
    The fill is UNGUARDED (a plain set): a write that deletes the key can race a reader's fill; the bound is the TTL."""
    REQUIRED = ("ttl_ms",)
    METRICS = ("store_error", "invalidate_failed")

    def __init__(self, world, cfg):
        super().__init__(world, cfg)
        self.ttl = cfg["ttl_ms"]

    def _get(self, node, key):
        try:
            val = self.store.get(key)
            if val is not None:
                return res(val, "hit")
        except StoreError:  # fail open: a cache outage never fails a read
            self.m("store_error")
        try:
            value, _ver = self.origin.load(key)
        except OriginError:
            return res(None, "error", error="origin")  # nothing is stored for a failed load
        yield  # POINT: loaded, not yet stored
        if value is None:
            return res(None, "origin-notfound")
        try:
            self.store.set(key, value, self.ttl)
        except StoreError:
            self.m("store_error")
        return res(value, "origin")

    def _write(self, node, key, value):
        self.origin.commit(key, value)
        yield  # POINT: committed, the key not yet deleted
        try:
            self.store.delete(key)
        except StoreError:
            self.m("invalidate_failed")
        return res(value, "committed")


class WriteThrough(Subject):
    """Commit first, then put the value in the cache under its version; an older version never replaces a newer one."""
    REQUIRED, OPTIONAL = ("ttl_ms",), ("guard",)
    METRICS = ("store_error", "older_refused", "tombstone_failed")

    def __init__(self, world, cfg):
        super().__init__(world, cfg)
        self.ttl = cfg["ttl_ms"]
        self.guard = cfg.get("guard", "version")
        if self.guard not in ("version", "none"):
            raise ConfigError("guard must be version or none")

    def _get(self, node, key):
        try:
            env = self.store.get(key)
            if env is not None and not env.get("tomb"):  # a tombstone only carries a version: it is a miss
                return res(env["val"], "hit")
        except StoreError:
            self.m("store_error")
        value, ver = self.origin.load(key)
        yield  # POINT: read at a version, not yet stored
        if value is None:
            return res(None, "origin-notfound")
        self._put(key, value, ver)
        return res(value, "origin")

    def _put(self, key, value, ver):
        try:
            if self.guard == "none":
                self.store.set(key, {"v": ver, "val": value}, self.ttl)
            elif not self.store.set_if_newer(key, {"v": ver, "val": value}, self.ttl): self.m("older_refused")
        except StoreError:
            self.m("store_error")
            try:
                # never leave the previous value behind a write that could not be cached; the tombstone keeps the version,
                # so an older fill arriving after the repair is still refused
                self.store.set_if_newer(key, {"v": ver, "tomb": True}, self.ttl)
            except StoreError:
                self.m("tombstone_failed")  # the TTL is the remaining bound

    def _write(self, node, key, value):
        ver = self.origin.commit(key, value)  # a failed commit leaves the cache untouched
        yield  # POINT: committed at a version, the cache not yet updated
        self._put(key, value, ver)
        return res(value, "committed")


class WriteBehind(Subject):
    """Acknowledge from the cache, flush to the origin later. Bounded queue, one entry per key, loss window stated."""
    REQUIRED, OPTIONAL = ("ttl_ms", "max_queue", "flush_interval_ms"), ("flush_batch",)
    METRICS = ("rejected", "store_error", "flush_failed", "flushed", "lost_writes")

    def __init__(self, world, cfg):
        super().__init__(world, cfg)
        self.ttl = cfg["ttl_ms"]
        self.max_queue = cfg["max_queue"]
        self.interval = cfg["flush_interval_ms"]
        self.batch = cfg.get("flush_batch", self.max_queue)
        if self.batch < 1 or self.max_queue < 1 or self.interval < 1:
            raise ConfigError("max_queue, flush_interval_ms and flush_batch must be at least 1")
        self.queue = {}        # key -> [value, enqueue time of the OLDEST unflushed write of that key]
        self.last_flush = None  # the scheduled time of the previous flush
        self.order = []        # keys in the order they reached the origin

    def _get(self, node, key):
        val = self._read(key)
        if val is not None:
            return res(val, "hit")
        value, _ver = self.origin.load(key)
        yield  # POINT: loaded, not yet stored
        if value is not None:
            try:
                self.store.set(key, value, self.ttl)
            except StoreError:
                self.m("store_error")
        return res(value, "origin")

    def _write(self, node, key, value):
        if key not in self.queue and len(self.queue) >= self.max_queue:
            self.m("rejected")
            return res(None, "rejected", error="queue_full")  # backpressure to the caller, never a silent drop
        try:
            self.store.set(key, value, self.ttl)
        except StoreError:
            self.m("store_error")
        self.queue[key] = [value, self.queue[key][1] if key in self.queue else self.clock.ms]
        yield  # POINT: acknowledged; the write exists only in the queue and the cache
        return res(value, "queued")

    def _flush_batch(self):
        for key in list(self.queue)[: self.batch]:
            try:
                self.origin.commit(key, self.queue[key][0])
            except OriginError:
                self.m("flush_failed")
                return False  # the entry stays queued and is retried on the next flush
            del self.queue[key]
            self.order.append(key)
            self.m("flushed")
        return True

    def flush(self):
        self._flush_batch()

    def on_tick(self):
        """One batch per interval, at scheduled times, however far the clock jumped: a due flush never waits for the next tick."""
        while self.queue:
            due_at = min(e[1] for e in self.queue.values()) + self.interval
            if self.last_flush is not None:
                due_at = max(due_at, self.last_flush + self.interval)
            if self.clock.ms < due_at:
                break
            self.last_flush = due_at
            if not self._flush_batch():
                break

    def crash(self, node):
        self.m("lost_writes", len(self.queue))
        self.queue = {}

    def observe(self):
        out = super().observe()
        out["queue_len"] = len(self.queue)
        out["flush_order"] = list(self.order)
        return out


def jittered_ttl(base_ms, frac, u):
    """base * (1 + frac * (2u - 1)): uniform over base*(1-frac) .. base*(1+frac) for u in [0, 1]."""
    return max(1, int(round(base_ms * (1 + frac * (2 * u - 1)))))


class TtlJitter(Subject):
    REQUIRED = ("base_ttl_ms", "jitter_frac")
    METRICS = ("store_error",)

    def __init__(self, world, cfg):
        super().__init__(world, cfg)
        self.base = cfg["base_ttl_ms"]
        self.frac = cfg["jitter_frac"]
        if not 0.1 <= self.frac <= 0.2:
            raise ConfigError("jitter_frac must be within [0.1, 0.2]")
        self.assigned = set()

    def _ttl(self):
        ttl = jittered_ttl(self.base, self.frac, self.rng.next())
        self.assigned.add(ttl)
        return ttl

    def _get(self, node, key):
        val = self._read(key)
        if val is not None:
            return res(val, "hit")
        value, _ver = self.origin.load(key)
        yield  # POINT: loaded, not yet stored
        if value is not None:
            self.store.set(key, value, self._ttl())
        return res(value, "origin")

    def fill_many(self, count, prefix, value):
        for i in range(count):
            self.store.set("%s%d" % (prefix, i), value, self._ttl())

    def observe(self):
        out = super().observe()
        out["ttl_min"] = min(self.assigned) if self.assigned else None
        out["ttl_max"] = max(self.assigned) if self.assigned else None
        out["ttl_distinct"] = len(self.assigned)
        out["live"] = len(self.store.live_items())
        return out


class _Loader(Subject):
    """Shared by the stampede subjects: load from the origin, fill the cache."""

    def _fill(self, key, value):
        try:
            self.store.set(key, value, self.cfg["ttl_ms"])
        except StoreError:
            self.m("store_error")


class SingleFlight(_Loader):
    """One load per key per process: later callers wait on the load in flight and share its result, success or failure."""
    REQUIRED = ("ttl_ms",)
    METRICS = ("store_error", "joined")

    def _get(self, node, key):
        val = self._read(key)
        if val is not None:
            return res(val, "hit")
        flight = node.inflight.get(key)
        if flight is not None:
            self.m("joined")
            while not flight["done"]:
                yield  # POINT: waiting on the load in flight
            return dict(flight["result"], source="joined")
        flight = node.inflight[key] = {"done": False, "result": None}
        try:
            yield  # POINT: the load is in flight; joiners attach here
            value, _ver = self.origin.load(key)
            if value is not None:
                self._fill(key, value)
            flight["result"] = res(value, "origin")
        except OriginError:
            flight["result"] = res(None, "error", error="origin")
        flight["done"] = True
        del node.inflight[key]
        return flight["result"]


class LeaseFlight(_Loader):
    """One load per key across processes: a lease with a TTL and a token; the losers poll, bounded, then fail open.
    A write deletes the key AND voids the lease; a fill is accepted only while its lease token is still held."""
    REQUIRED = ("ttl_ms", "lease_ms", "poll_ms", "max_wait_ms")
    METRICS = ("store_error", "lease_lost", "lease_unavailable", "wait_cap", "fill_refused")

    def __init__(self, world, cfg):
        super().__init__(world, cfg)
        self.lease_ms, self.poll_ms, self.max_wait_ms = cfg["lease_ms"], cfg["poll_ms"], cfg["max_wait_ms"]

    def _fill_guarded(self, key, value, lease_key, token):
        try:
            if token is None:
                self.store.set(key, value, self.cfg["ttl_ms"])  # no lease to check (fail open, or the wait cap passed): TTL-bounded
            elif not self.store.set_if_held(key, value, lease_key, token, self.cfg["ttl_ms"]):
                self.m("fill_refused")
        except StoreError:
            self.m("store_error")

    def _get(self, node, key):
        val = self._read(key)
        if val is not None:
            return res(val, "hit")
        lease_key, token = "lease:" + key, None
        try:
            token = self.store.acquire(lease_key, self.lease_ms)
            won = token is not None
        except StoreError:
            won = True  # fail open: with no lease service the caller loads directly
            self.m("lease_unavailable")
        waited = 0
        if not won:
            self.m("lease_lost")
            while waited < self.max_wait_ms:
                self.clock.tick(self.poll_ms)
                waited += self.poll_ms
                yield  # POINT: one poll interval of simulated time has passed
                val = self._read(key)
                if val is not None:
                    return res(val, "waited", waited_ms=waited)
            self.m("wait_cap")
        value, _ver = self.origin.load(key)
        yield  # POINT: loaded, not yet stored
        if value is not None:
            self._fill_guarded(key, value, lease_key, token)
        return res(value, "origin" if won else "origin-after-wait", waited_ms=waited)

    def _write(self, node, key, value):
        self.origin.commit(key, value)
        yield  # POINT: committed, neither the key nor the lease deleted yet
        for k in (key, "lease:" + key):
            try:
                self.store.delete(k)
            except StoreError:
                self.m("store_error")
        return res(value, "committed")


class XFetch(_Loader):
    """Probabilistic early refresh: refresh when now - delta*beta*ln(u) >= expiry, one refresher per key per process."""
    REQUIRED, OPTIONAL = ("ttl_ms",), ("beta",)
    METRICS = ("store_error", "refresh_failed", "refreshed")

    def __init__(self, world, cfg):
        super().__init__(world, cfg)
        self.beta = cfg.get("beta", 1.0)

    def _load_fill(self, key):
        t0 = self.clock.ms
        value, _ver = self.origin.load(key)
        delta = self.clock.ms - t0  # the measured cost of one load
        yield  # POINT: loaded, not yet stored
        if value is not None:
            ttl = self.cfg["ttl_ms"]
            try:
                self.store.set(key, {"val": value, "delta": delta, "exp": self.clock.ms + ttl}, ttl)
            except StoreError:
                self.m("store_error")
        return value

    def _get(self, node, key):
        env = self._read(key)
        if env is not None:
            u = max(self.rng.next(), 1e-12)  # u is in (0, 1]; log(0) is undefined
            if self.clock.ms - env["delta"] * self.beta * math.log(u) >= env["exp"] and key not in node.refreshing:
                node.refreshing.add(key)
                try:
                    value = yield from self._load_fill(key)
                except OriginError:
                    self.m("refresh_failed")
                    return res(env["val"], "hit")  # the cached value is still valid: a failed refresh costs nothing
                finally:
                    node.refreshing.discard(key)
                self.m("refreshed")
                return res(value, "refreshed")
            return res(env["val"], "hit")
        value = yield from self._load_fill(key)
        return res(value, "origin")


class StaleCache(_Loader):
    """Fresh for fresh_ttl_ms; stale-while-revalidate for swr_ms (serve, revalidate once); stale-if-error for sie_ms."""
    REQUIRED = ("fresh_ttl_ms", "swr_ms", "sie_ms", "retain_ms")
    METRICS = ("store_error", "revalidations", "revalidate_failed")

    def __init__(self, world, cfg):
        super().__init__(world, cfg)
        self.fresh, self.swr, self.sie = cfg["fresh_ttl_ms"], cfg["swr_ms"], cfg["sie_ms"]
        self.retain = cfg["retain_ms"]

    def _store(self, key, value):
        try:
            self.store.set(key, {"val": value, "fresh_until": self.clock.ms + self.fresh}, self.retain)
        except StoreError:
            self.m("store_error")

    def _get(self, node, key):
        env = self._read(key)
        now = self.clock.ms
        if env is not None:
            if now < env["fresh_until"]:
                return res(env["val"], "hit")
            if now < env["fresh_until"] + self.swr:
                if key not in node.bg: node.bg.append(key)
                return res(env["val"], "stale-while-revalidate")
        try:
            value, _ver = self.origin.load(key)
        except OriginError:
            if env is not None and now < env["fresh_until"] + self.sie:
                return res(env["val"], "stale-if-error")
            return res(None, "error", error="origin")
        yield  # POINT: loaded, not yet stored
        if value is not None:
            self._store(key, value)
        return res(value, "origin")

    def drain(self):
        for node in list(self.w.nodes.values()):
            work, node.bg = node.bg, []
            for key in work:
                self.m("revalidations")
                try:
                    value, _ver = self.origin.load(key)
                except OriginError:
                    self.m("revalidate_failed")  # the entry stays as it is; the next stale read queues another try
                    continue
                if value is not None:
                    self._store(key, value)


class NegativeCache(Subject):
    """Not-found is cached under its own short TTL and its own marker; an origin error is never cached; a create clears it.
    Markers and values are filled under the same lease as cache-aside, so a marker computed before a create is refused."""
    REQUIRED, OPTIONAL = ("ttl_ms", "neg_ttl_ms"), ("guard",)
    METRICS = ("store_error", "fill_refused", "lease_held", "invalidate_failed")

    def __init__(self, world, cfg):
        super().__init__(world, cfg)
        self.ttl, self.neg_ttl = cfg["ttl_ms"], cfg["neg_ttl_ms"]
        self.guard = cfg.get("guard", "lease")
        if self.guard not in ("lease", "none"):
            raise ConfigError("guard must be lease or none")

    def _fill(self, key, envelope, ttl, token):
        try:
            if self.guard == "lease":
                if token is not None and not self.store.set_with_lease(key, envelope, token, ttl): self.m("fill_refused")
            else:
                self.store.set(key, envelope, ttl)
        except StoreError:
            self.m("store_error")

    def _get(self, node, key):
        env, token = None, None
        try:
            if self.guard == "lease":
                state, val = self.store.lease_get(key)
                env, token = (val, None) if state == "hit" else (None, val)
                if state == "held":
                    self.m("lease_held")
            else:
                env = self.store.get(key)
        except StoreError:  # a store error is neither a hit nor an absence: no marker is written without a lease
            self.m("store_error")
        if env is not None:
            if env.get("neg"):
                return res(None, "negative")
            return res(env["val"], "hit")
        try:
            value, _ver = self.origin.load(key)
        except OriginError:
            return res(None, "error", error="origin")  # an error is not "not found": it is never cached
        yield  # POINT: loaded, not yet stored
        if value is None:
            self._fill(key, {"neg": True}, self.neg_ttl, token)
            return res(None, "origin-notfound")
        self._fill(key, {"val": value}, self.ttl, token)
        return res(value, "origin")

    def _write(self, node, key, value):
        self.origin.commit(key, value)
        yield  # POINT: committed (a create or an update), the marker not yet cleared
        try:
            self.store.delete(key)
        except StoreError:
            self.m("invalidate_failed")
        return res(value, "committed")


class TwoTier(Subject):
    """L1 per process, L2 shared. L1 never outlives its L2 entry; invalidation fans out on a bus that may drop or delay messages;
    the L2 fill is lease-guarded and a refused fill fills neither tier."""
    REQUIRED, OPTIONAL = ("l1_ttl_ms", "l2_ttl_ms", "l1_max_entries"), ("l2_guard",)
    METRICS = ("store_error", "invalidate_failed", "bus_dropped", "bus_delayed", "fill_refused", "lease_held")

    def __init__(self, world, cfg):
        super().__init__(world, cfg)
        self.l1_ttl, self.l2_ttl, self.l1_max = cfg["l1_ttl_ms"], cfg["l2_ttl_ms"], cfg["l1_max_entries"]
        if self.l1_ttl > self.l2_ttl:
            raise ConfigError("l1_ttl_ms must not exceed l2_ttl_ms")
        self.l2_guard = cfg.get("l2_guard", "lease")
        if self.l2_guard not in ("lease", "none"):
            raise ConfigError("l2_guard must be lease or none")
        self.pending = []  # delayed bus messages: (deliver_at, node name, key)

    def _l1_put(self, node, key, value, ttl):
        node.l1[key] = (value, self.clock.ms + ttl)
        while len(node.l1) > self.l1_max: node.l1.pop(next(iter(node.l1)))

    def _fill_l2(self, key, value, token):
        try:
            if self.l2_guard == "lease":
                if token is not None and self.store.set_with_lease(key, value, token, self.l2_ttl):
                    return True
                self.m("fill_refused")
                return False
            self.store.set(key, value, self.l2_ttl)
            return True
        except StoreError:
            self.m("store_error")
            return False

    def _get(self, node, key):
        e = node.l1.get(key)
        if e is not None and e[1] > self.clock.ms:
            return res(e[0], "l1")
        node.l1.pop(key, None)
        val, left, token = None, None, None
        try:
            if self.l2_guard == "lease":
                state, got = self.store.lease_get(key)
                val, token = (got, None) if state == "hit" else (None, got)
                if state == "held":
                    self.m("lease_held")
            else:
                val = self.store.get(key)
            if val is not None:
                left = self.store.ttl_left(key)
        except StoreError:
            self.m("store_error")
        if val is not None:
            l1_for = min(self.l1_ttl, left) if left else self.l1_ttl
            self._l1_put(node, key, val, l1_for)
            return res(val, "l2")
        value, _ver = self.origin.load(key)
        yield  # POINT: loaded, not yet stored in either tier
        if value is None:
            return res(None, "origin-notfound")
        if self._fill_l2(key, value, token):
            self._l1_put(node, key, value, self.l1_ttl)
        return res(value, "origin")

    def _write(self, node, key, value):
        self.origin.commit(key, value)
        yield  # POINT: committed, no tier invalidated yet
        try:
            self.store.delete(key)
        except StoreError:
            self.m("invalidate_failed")
        node.l1.pop(key, None)  # the writer's own process is invalidated before anything can go wrong on the bus
        for other in list(self.w.nodes.values()):
            if other is node:
                continue
            r = self.w.faults.take("bus", "deliver")
            if r is not None and r["mode"] == "drop":
                self.m("bus_dropped")
                continue
            if r is not None and r["mode"] == "slow":
                self.m("bus_delayed")
                self.pending.append((self.clock.ms + r["ms"], other.name, key))
                continue
            other.l1.pop(key, None)
        return res(value, "committed")

    def on_tick(self):
        due = [p for p in self.pending if p[0] <= self.clock.ms]
        self.pending = [p for p in self.pending if p not in due]
        for _at, name, key in due:
            if name in self.w.nodes:
                self.w.nodes[name].l1.pop(key, None)

    def observe(self):
        out = super().observe()
        out["l1_size"] = {n: len(node.l1) for n, node in self.w.nodes.items()}
        return out


class Guards(Subject):
    """Hot-key replicas (reads spread over N copies, a write deletes all of them) and a cap on cached value size.
    Each replica is filled under the aside lease (a delete of that replica voids it), or unguarded with `guard: none`."""
    REQUIRED, OPTIONAL = ("ttl_ms", "max_value_bytes"), ("hot_keys", "replicas", "guard")
    METRICS = ("store_error", "big_value_skipped", "invalidate_failed", "fill_refused", "lease_held")

    def __init__(self, world, cfg):
        super().__init__(world, cfg)
        self.ttl, self.max_bytes = cfg["ttl_ms"], cfg["max_value_bytes"]
        self.hot, self.n = set(cfg.get("hot_keys", [])), cfg.get("replicas", 1)
        self.guard = cfg.get("guard", "lease")
        if self.guard not in ("lease", "none"):
            raise ConfigError("guard must be lease or none")

    def _slot(self, key):
        if key in self.hot:
            return "%s#%d" % (key, min(self.n - 1, int(self.rng.next() * self.n)))
        return key

    def _fill(self, slot, value, token):
        try:
            if self.guard == "lease":
                if token is not None and not self.store.set_with_lease(slot, value, token, self.ttl): self.m("fill_refused")
            else:
                self.store.set(slot, value, self.ttl)
        except StoreError:
            self.m("store_error")

    def _get(self, node, key):
        slot, token = self._slot(key), None
        try:
            if self.guard == "lease":
                state, val = self.store.lease_get(slot)
                if state == "hit":
                    return res(val, "hit")
                token = val  # None when another reader holds this replica's lease: serve from the origin, do not fill
                if state == "held":
                    self.m("lease_held")
            else:
                val = self.store.get(slot)
                if val is not None:
                    return res(val, "hit")
        except StoreError:
            self.m("store_error")
        value, _ver = self.origin.load(key)
        yield  # POINT: loaded, not yet stored
        if value is None:
            return res(None, "origin-notfound")
        if len(value.encode("utf-8")) > self.max_bytes:
            self.m("big_value_skipped")
            return res(value, "origin-uncached")  # served, never stored, never an error
        self._fill(slot, value, token)
        return res(value, "origin")

    def _write(self, node, key, value):
        self.origin.commit(key, value)
        yield  # POINT: committed, no copy deleted yet
        slots = [key] + (["%s#%d" % (key, i) for i in range(self.n)] if key in self.hot else [])
        for s in slots:
            try:
                self.store.delete(s)
            except StoreError:
                self.m("invalidate_failed")
        return res(value, "committed")


SUBJECTS = {
    "aside": CacheAside, "read_through": ReadThrough, "write_through": WriteThrough, "write_behind": WriteBehind,
    "ttl_jitter": TtlJitter, "single_flight": SingleFlight, "lease": LeaseFlight, "xfetch": XFetch,
    "swr": StaleCache, "negative": NegativeCache, "two_tier": TwoTier, "guards": Guards, "http_shared_cache": HttpSharedCache,
    "materialized_view": MaterializedView, "in_process_cache": InProcessCache,
}
