"""core.py -- the deterministic doubles every reference pattern runs on: a clock that only moves when told to,
a scripted random source, a fake key-value store and a fake origin (the database), both with fault injection,
and a tiny cooperative task engine so two callers can be interleaved at named points without threads.

Nothing here sleeps, reads the wall clock, draws from a global random source or opens a socket. Standard library only.
"""
MAX_STEPS = 20000  # a task engine run that needs more steps than this is a livelock, reported as a failure


class StoreError(Exception):
    """The fake store refused an operation (injected fault)."""


class OriginError(Exception):
    """The fake origin refused an operation (injected fault)."""


class ConfigError(Exception):
    """A pattern refused its configuration."""


class Livelock(Exception):
    """The task engine ran out of steps."""


class Clock:
    def __init__(self):
        self.ms = 0

    def tick(self, ms):
        if ms < 0:
            raise ValueError("a clock never moves back")
        self.ms += ms


class ScriptedRng:
    """next() cycles through a scripted list of floats in [0, 1]; {"sweep": n} scripts i/n for i in 0..n-1."""

    def __init__(self, spec):
        if isinstance(spec, dict):
            n = int(spec["sweep"])
            spec = [i / n for i in range(n)]
        self.values = list(spec) if spec else [0.5]
        self.i = 0
        self.draws = 0

    def next(self):
        v = self.values[self.i % len(self.values)]
        self.i += 1
        self.draws += 1
        return v


class Faults:
    """Rules {target, op, mode, times, ms}. mode: fail (raise), drop (pretend it worked), slow (advance the clock by ms)."""

    def __init__(self):
        self.rules = []

    def add(self, target, op, mode, times=1, ms=0):
        self.rules.append({"target": target, "op": op, "mode": mode, "times": times, "ms": ms})

    def take(self, target, op):
        for r in self.rules:
            if r["target"] == target and r["op"] == op and r["times"] > 0:
                r["times"] -= 1
                return r
        return None


def _live(entry, now):
    return entry is not None and (entry[1] is None or entry[1] > now)


class FakeStore:
    def __init__(self, clock, faults, latency_ms=0):
        self.clock, self.faults, self.latency_ms = clock, faults, latency_ms
        self.data = {}      # key -> [value, expires_at_ms or None]
        self.leases = {}    # key -> token, the miss lease of the memcached meta protocol / a Redis lease key
        self.token = 0
        self.calls = {}

    def _io(self, op):
        self.calls[op] = self.calls.get(op, 0) + 1
        self.clock.tick(self.latency_ms)
        r = self.faults.take("store", op)
        if r is None:
            return None
        if r["mode"] == "fail":
            raise StoreError(op)
        if r["mode"] == "slow":
            self.clock.tick(r["ms"])
            return None
        return r["mode"]

    def _entry(self, key):
        e = self.data.get(key)
        if e is not None and not _live(e, self.clock.ms):
            del self.data[key]
            return None
        return e

    def get(self, key):
        self._io("get")
        e = self._entry(key)
        return None if e is None else e[0]

    def ttl_left(self, key):
        e = self._entry(key)
        return None if e is None or e[1] is None else e[1] - self.clock.ms

    def set(self, key, value, ttl_ms=None):
        if self._io("set") == "drop":
            return
        self.data[key] = [value, None if ttl_ms is None else self.clock.ms + ttl_ms]

    def delete(self, key):
        if self._io("delete") == "drop":
            return  # a lost delete: the caller believes it worked
        self.data.pop(key, None)
        self.leases.pop(key, None)  # a delete invalidates every outstanding lease on the key

    def set_nx(self, key, value, ttl_ms=None):
        self._io("set_nx")
        if self._entry(key) is not None:
            return False
        self.data[key] = [value, None if ttl_ms is None else self.clock.ms + ttl_ms]
        return True

    def lease_get(self, key):
        """("hit", value) or ("miss", token): a miss hands out a lease token."""
        self._io("get")
        e = self._entry(key)
        if e is not None:
            return "hit", e[0]
        self.token += 1
        self.leases[key] = self.token
        return "miss", self.token

    def set_with_lease(self, key, value, token, ttl_ms):
        self._io("set")
        if self.leases.get(key) != token:
            return False  # the key was deleted (or leased again) since the miss: the fill is stale
        self.leases.pop(key, None)
        self.data[key] = [value, self.clock.ms + ttl_ms]
        return True

    def set_if_newer(self, key, envelope, ttl_ms):
        """envelope {"v": version, "val": ...}: refuse to replace a higher version with a lower one."""
        self._io("set")
        e = self._entry(key)
        if e is not None and isinstance(e[0], dict) and e[0].get("v", -1) > envelope["v"]:
            return False
        self.data[key] = [envelope, self.clock.ms + ttl_ms]
        return True

    def live_items(self):
        out = {}
        for k in list(self.data):
            e = self._entry(k)
            if e is not None:
                out[k] = {"value": e[0], "ttl_ms": None if e[1] is None else e[1] - self.clock.ms}
        return out


class FakeOrigin:
    """The database. Rows are {key: value}; a missing key is not found. Each commit bumps a per-key version."""

    def __init__(self, clock, faults, rows, load_latency_ms=0):
        self.clock, self.faults, self.load_latency_ms = clock, faults, load_latency_ms
        self.rows = dict(rows)
        self.versions = {k: 1 for k in rows}
        self.calls = {}

    def _io(self, op):
        self.calls[op] = self.calls.get(op, 0) + 1
        r = self.faults.take("origin", op)
        if r is not None and r["mode"] == "fail":
            raise OriginError(op)
        if r is not None and r["mode"] == "slow":
            self.clock.tick(r["ms"])

    def load(self, key):
        """(value or None, version); the read takes load_latency_ms of simulated time."""
        self._io("load")
        self.clock.tick(self.load_latency_ms)
        return self.rows.get(key), self.versions.get(key, 0)

    def commit(self, key, value):
        self._io("commit")
        self.rows[key] = value
        self.versions[key] = self.versions.get(key, 0) + 1
        return self.versions[key]


class Task:
    """A generator stepped one yield at a time. The generator's return value is the task's result."""

    def __init__(self, gen):
        self.gen, self.done, self.result = gen, False, None

    def step(self):
        if self.done:
            raise ValueError("stepped a finished task")
        try:
            next(self.gen)
        except StopIteration as stop:
            self.done, self.result = True, stop.value

    def abandon(self):
        self.gen.close()
        self.done = True


def finish(gen):
    t = Task(gen)
    n = 0
    while not t.done:
        t.step()
        n += 1
        if n > MAX_STEPS:
            raise Livelock("a single task did not finish")
    return t.result


def round_robin(tasks):
    """One step of every unfinished task per round, in list order, until all finish."""
    n = 0
    while any(not t.done for t in tasks):
        for t in tasks:
            if not t.done:
                t.step()
        n += 1
        if n > MAX_STEPS:
            raise Livelock("tasks did not finish")

