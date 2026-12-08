"""streamq.py - reference client of the work queue (stdlib only: socket + ssl, RESP2).

Contract: AT-LEAST-ONCE delivery. A handler can run more than once for one entry (crash before
XACK, claim by another consumer after min-idle, dead-letter retry). Exactly-once EFFECTS are the
consumer's job: the entry carries an idempotency key (field `idem`) and `Consumer` skips an
entry whose key the effect store already holds. Ordering holds per stream in id order for first
delivery only; a redelivered entry arrives after later ones and possibly at another consumer.
"""
import os
import secrets
import socket
import ssl
import threading
import time


class RespError(Exception):
    def __init__(self, text):
        super().__init__(text)
        self.text = text


class Conn:
    def __init__(self, host, port, cafile, user, password, timeout=10.0):
        ctx = ssl.create_default_context(cafile=cafile)
        raw = socket.create_connection((host, port), timeout=timeout)
        self.s = ctx.wrap_socket(raw, server_hostname=host)
        self.f = self.s.makefile("rb")
        self.cmd("AUTH", user, password)

    def close(self):
        try:
            self.f.close()
            self.s.close()
        except OSError:
            pass

    def cmd(self, *args):
        out = [b"*%d\r\n" % len(args)]
        for a in args:
            b = a if isinstance(a, bytes) else str(a).encode()
            out.append(b"$%d\r\n%s\r\n" % (len(b), b))
        self.s.sendall(b"".join(out))
        return self._read()

    def _read(self):
        line = self.f.readline()
        if not line:
            raise ConnectionError("connection closed")
        t, rest = line[:1], line[1:-2]
        if t == b"+":
            return rest.decode()
        if t == b"-":
            raise RespError(rest.decode())
        if t == b":":
            return int(rest)
        if t == b"$":
            n = int(rest)
            if n < 0:
                return None
            data = self.f.read(n + 2)[:-2]
            return data.decode("utf-8", "replace")
        if t == b"*":
            n = int(rest)
            return None if n < 0 else [self._read() for _ in range(n)]
        raise ConnectionError("unexpected RESP type %r" % t)


def pairs(flat):
    return {flat[i]: flat[i + 1] for i in range(0, len(flat), 2)}


def consumer_name(prefix="c"):
    """A consumer name that is UNIQUE per process start: host-pid-random. A name reused by a new process would
    inherit the old one's pending entries and make Janitor.deregister's check-then-delete lose fresh ones."""
    return "%s-%s-%d-%s" % (prefix, socket.gethostname()[:20], os.getpid(), secrets.token_hex(3))


SWEEP_FLOOR_MS = 60000           # the sweep idle bound is never below this, nor below 10 x the claim min-idle
LIB_NAME = "streamguards"
LIB_VERSION = 2                  # the version conf/functions/streamguards.lua reports through streamguards_version
DEFAULT_SWEEP_IDLE_MS = 3600000   # 1 h: far above min-idle (1 s) and above any worker's poll period


def idn(i):  # stream id -> (ms, seq) for ordering
    a, b = i.split("-")
    return (int(a), int(b))


class Producer:
    """XADD only. NOMKSTREAM: the stream and its group are provisioned, a typo creates nothing.
    The producer never trims: a full server answers OOM (backpressure), it never drops work."""

    def __init__(self, conn):
        self.c = conn

    def add(self, stream, idem, fields):
        args = ["XADD", stream, "NOMKSTREAM", "*", "idem", idem]
        for k, v in fields.items():
            args += [k, v]
        got = self.c.cmd(*args)
        if got is None:
            raise RespError("stream %s does not exist (provision it with XGROUP CREATE ... MKSTREAM)" % stream)
        return got


class Consumer:
    """A group member. poll(): idle entries (XAUTOCLAIM: a crashed consumer's, and this one's own failed
    ones), then new ones ('>'). Every delivery goes through handle(): dedup, delivery cap, handler, XACK.
    There is no "own pending" re-read: the name is new per process start, so a restart owns nothing."""

    def __init__(self, conn, dlq_conn, stream, group, name, dlq, effects, handler,
                 max_deliveries=3, min_idle_ms=1000, count=10, max_claim_pages=10):
        # dlq_conn: a SECOND connection as the `deadletter` user. The consumer role holds no XADD
        # (XADD ... MAXLEN would let it delete unacknowledged entries), so the dead letter goes out on it.
        self.dlq_conn = dlq_conn
        self.c, self.stream, self.group, self.name, self.dlq = conn, stream, group, name, dlq
        self.effects, self.handler = effects, handler
        self.max_deliveries, self.min_idle_ms, self.count = max_deliveries, min_idle_ms, count
        self.max_claim_pages, self._cursor = max_claim_pages, "0-0"

    # --- reads -------------------------------------------------------------------------
    def _entries(self, raw):
        # a trimmed-away entry that is still pending comes back with nil fields: (id, None)
        return [(e[0], pairs(e[1]) if e[1] is not None else None) for e in (raw or [])]

    def claim_idle(self):
        """Claim up to `count` entries idle >= min_idle_ms. XAUTOCLAIM scans only about count*10 pending
        entries per call and returns a cursor: follow it, or busy entries at the head of the pending list
        starve the idle ones behind them. r[2] (ids deleted from the stream) is dropped by the server itself.
        At most `max_claim_pages` XAUTOCLAIM calls per invocation: a huge pending list must not hold the loop
        (new entries wait behind it). A call that spends its pages without a find leaves the cursor, and the
        next call resumes there; reaching the end of the list or a find restarts from the start."""
        start = self._cursor
        for _ in range(self.max_claim_pages):
            r = self.c.cmd("XAUTOCLAIM", self.stream, self.group, self.name, self.min_idle_ms, start, "COUNT", self.count)
            got = self._entries(r[1])
            if got or r[0] == "0-0":
                self._cursor = "0-0"
                return got
            start = r[0]
        self._cursor = start
        return []

    def read_new(self, block_ms=0):
        args = ["XREADGROUP", "GROUP", self.group, self.name, "COUNT", self.count]
        if block_ms:
            args += ["BLOCK", block_ms]
        r = self.c.cmd(*(args + ["STREAMS", self.stream, ">"]))
        return self._entries(r[0][1]) if r else []

    def pending_info(self, eid):
        """(owner, delivery count) of an entry in the group's pending list, (None, 0) if it is not pending."""
        r = self.c.cmd("XPENDING", self.stream, self.group, eid, eid, 1)
        return (r[0][1], r[0][3]) if r else (None, 0)

    # --- one delivery ------------------------------------------------------------------
    def dead_letter(self, eid, fields, reason, count):
        args = ["XADD", self.dlq, "*", "orig_id", eid, "orig_stream", self.stream, "group", self.group,
                "reason", reason, "deliveries", count]
        for k, v in fields.items():
            args += ["orig." + k, v]
        self.dlq_conn.cmd(*args)
        self.c.cmd("XACK", self.stream, self.group, eid)

    def _dead(self, eid, fields, reason, n):
        try:
            self.dead_letter(eid, fields, reason, n)
        except (RespError, OSError):   # the append failed: the original stays pending (never acked unarchived)
            return "dead-failed"
        return "dead"

    def handle(self, eid, fields):
        # A batch of `count` entries starts idling when DELIVERED and is handled one after another: entry k can be
        # claimed by another consumer while this one is still on entry k-1. Never run, dead-letter or ack an
        # entry this consumer no longer owns. The check and the act are two commands: a claim between them is
        # still possible, so keep min_idle_ms > count x the longest handler time (or count=1) and make the effect idempotent.
        owner, n = self.pending_info(eid)
        if owner != self.name:
            return "lost"
        if fields is None:  # deleted or trimmed while pending: nothing to process, drop the pending record
            self.c.cmd("XACK", self.stream, self.group, eid)
            return "gone"
        if n > self.max_deliveries:
            return self._dead(eid, fields, "max-deliveries-exceeded", n)
        idem = fields.get("idem")
        if idem is not None and idem in self.effects:
            self.c.cmd("XACK", self.stream, self.group, eid)
            return "dedup"
        try:
            self.handler(eid, fields, self.effects)
        except Exception as exc:  # poison or crash-like failure: leave it pending
            if n >= self.max_deliveries:
                return self._dead(eid, fields, "handler-failed: %s" % type(exc).__name__, n)
            return "failed"
        owner, _ = self.pending_info(eid)   # an XACK by a non-owner succeeds and would drop the NEW owner's pending record
        if owner != self.name:
            return "lost-after-effect"
        self.c.cmd("XACK", self.stream, self.group, eid)
        return "acked"

    def _run(self, batch):
        return [(eid, self.handle(eid, fields)) for eid, fields in batch()]

    def poll(self):
        """One round: entries idle >= min_idle_ms (any owner, this consumer included: that idle time
        IS the retry delay; it is also how a crashed worker's entries come back, under the new name of
        the restarted process), then new entries."""
        return self._run(self.claim_idle) + self._run(self.read_new)


class Janitor:
    """Trims by MINID, never by MAXLEN: only entries every group has delivered AND acked go.
    Safe bound = min(last-delivered-id of each group, oldest pending id of each group). The
    group state is read BEFORE the pending summary: a delivery that happens in between has an id
    above the last-delivered we read, so the bound can only be too low, never too high."""

    def __init__(self, conn, claim_min_idle_ms=1000, _unsafe_floor_override_for_tests=False, library_loader=None, metrics=None):
        self.c = conn
        self.metrics = metrics                 # a SweepMetrics: every sweep ends in ok() or failed()
        self.library_loader = library_loader   # operator-side callable that provisions the library (the janitor itself cannot load)
        self.claim_min_idle_ms = claim_min_idle_ms   # the consumers' configured min-idle: the sweep bound must dwarf it
        self._floor_override = _unsafe_floor_override_for_tests

    def groups(self, stream):
        return [pairs(g) for g in self.c.cmd("XINFO", "GROUPS", stream)]

    def safe_bound(self, stream):
        bound = None
        gs = self.groups(stream)          # first: last-delivered
        if not gs:  # no group at all: nothing was delivered to anyone, nothing is known consumed
            return None
        for g in gs:
            cand = [g["last-delivered-id"]]
            if int(g["pending"]) > 0:      # then: oldest pending
                oldest = self.c.cmd("XPENDING", stream, g["name"])[1]
                if oldest is not None:     # None: every pending entry was acked since the group read; last-delivered bounds it
                    cand.append(oldest)
            for c in cand:
                if bound is None or idn(c) < idn(bound):
                    bound = c
        return bound

    def trim(self, stream):
        b = self.safe_bound(stream)
        if b is None or b == "0-0":
            return 0
        return self.c.cmd("XTRIM", stream, "MINID", b)

    def deregister(self, stream, group, consumer):
        """XGROUP DELCONSUMER discards the consumer's pending entries: refuse unless it has none
        (let a live consumer XAUTOCLAIM them first)."""
        for row in self.c.cmd("XINFO", "CONSUMERS", stream, group):
            r = pairs(row)
            if r["name"] == consumer and int(r["pending"]) > 0:
                raise RespError("consumer %s still holds %s pending entries: claim them first" % (consumer, r["pending"]))
        return self.c.cmd("XGROUP", "DELCONSUMER", stream, group, consumer)

    def library_version(self):
        """The version the server's library reports, or None when it has none (absent, or older than versioning)."""
        try:
            return self.c.cmd("FCALL", "streamguards_version", 0)
        except RespError as e:
            if "Function not found" in e.text:
                return None
            raise

    def ensure_library(self):
        """The library must be present AND of version LIB_VERSION. Otherwise: provision it through `library_loader`
        and read the version again; with no loader, or when the version is still wrong, raise LibraryError. A library
        of another version is never used; a NEWER one is never replaced (LibraryError naming both versions)."""
        have = self.library_version()
        if have == LIB_VERSION:
            return
        if have is not None and have > LIB_VERSION:   # a NEWER library: another client version is ahead of this one; replacing it would make two versions undo each other for ever
            raise LibraryError("sweep library %s on the server is version %d, newer than this client's %d: not downgraded, nothing loaded; update this client"
                               % (LIB_NAME, have, LIB_VERSION))
        if self.library_loader is None:
            raise LibraryError("sweep library %s is %s on the server, the client expects version %d: load conf/functions/streamguards.lua as admin"
                               % (LIB_NAME, "absent or unversioned" if have is None else "version %r" % have, LIB_VERSION))
        self.library_loader()
        have = self.library_version()
        if have != LIB_VERSION:
            raise LibraryError("sweep library still reports version %r after loading, wanted %d" % (have, LIB_VERSION))

    def _fcall_sweep(self, *args):
        try:
            return self.c.cmd("FCALL", "sweep_consumer", 1, *args)
        except RespError as e:
            if "Function not found" not in e.text:
                raise
            self.ensure_library()                     # lost between the check and the call (restart, failover, a delete): once
            return self.c.cmd("FCALL", "sweep_consumer", 1, *args)

    def sweep_consumers(self, stream, group, idle_ms=DEFAULT_SWEEP_IDLE_MS, _before_call=None):
        """One sweep, counted: success moves the last-success timestamp, any exception counts a failure and propagates."""
        try:
            res = self._sweep(stream, group, idle_ms, _before_call)
        except Exception:
            if self.metrics is not None:
                self.metrics.failed()
            raise
        if self.metrics is not None:
            self.metrics.ok()
        return res

    def _sweep(self, stream, group, idle_ms, _before_call):
        """Remove registered consumers that are gone: ZERO pending entries and idle longer than `idle_ms`.
        Consumer names are unique per process start, so every restart leaves a record behind; without this sweep
        the list grows without bound and the group's consumer count never returns to zero.

        The delete is ATOMIC on the server: the function `sweep_consumer` (conf/functions/streamguards.lua) re-reads
        that consumer's pending count and idle time and deletes only if pending is 0 and idle >= idle_ms, in one step.
        No delivery can land between the check and the delete, so no pending record is ever discarded (DELCONSUMER
        discards them for good: an entry below last-delivered is never returned again). The list read here is only a
        prefilter. A name that holds pending entries is reported as `held` and kept until a live consumer claims them.
        A worker that does not poll for `idle_ms` may be swept while alive: harmless, its next read re-creates it.

        `idle_ms` has a floor (SWEEP_FLOOR_MS and 10 x the claim min-idle the janitor was built with): a lower value
        raises ValueError. Tests lower it with the explicitly named constructor override only."""
        floor = max(SWEEP_FLOOR_MS, 10 * self.claim_min_idle_ms)
        if idle_ms < floor and not self._floor_override:
            raise ValueError("sweep idle bound %d ms is below the floor %d ms (max of %d ms and 10 x the claim min-idle %d ms)"
                             % (idle_ms, floor, SWEEP_FLOOR_MS, self.claim_min_idle_ms))
        self.ensure_library()                         # before anything: an absent or foreign-version library is loud, never "nothing to do"
        removed, held = [], []
        for row in self.c.cmd("XINFO", "CONSUMERS", stream, group):
            r = pairs(row)
            if int(r["idle"]) <= idle_ms:
                continue
            if _before_call is not None:
                _before_call(r["name"])
            res = self._fcall_sweep(stream, group, r["name"], idle_ms)
            if res == "deleted":
                removed.append(r["name"])
            elif res == "pending":
                held.append(r["name"])
        return {"removed": removed, "held": held}


class SweepMetrics:
    """What the sweep reports about itself, in Prometheus text format: `render()` is the body for the host process's
    /metrics endpoint (or a textfile-collector file). The exporter cannot know the sweep ran, so the janitor says so.
    `last_success` starts at construction time: a janitor that never completes a sweep is stale from its start."""

    def __init__(self, now=time.time):
        self._now, self._lock = now, threading.Lock()
        self.last_success = now()
        self.failures = 0

    def ok(self):
        with self._lock:
            self.last_success = self._now()

    def failed(self):
        with self._lock:
            self.failures += 1

    def render(self):
        with self._lock:
            return ("# HELP streams_janitor_sweep_last_success_timestamp_seconds Unix time of the last sweep that completed (process start until the first).\n"
                    "# TYPE streams_janitor_sweep_last_success_timestamp_seconds gauge\n"
                    "streams_janitor_sweep_last_success_timestamp_seconds %.3f\n"
                    "# HELP streams_janitor_sweep_failures_total Sweeps that raised (a missing library, a refused call, a lost connection).\n"
                    "# TYPE streams_janitor_sweep_failures_total counter\n"
                    "streams_janitor_sweep_failures_total %d\n" % (self.last_success, self.failures))


class LibraryError(Exception):
    """The server-side function library is absent or of another version and could not be (re)loaded."""


def load_library(admin_conn, lua_text):
    """Provision the sweep library as an operator (FUNCTION LOAD REPLACE needs the admin role; the janitor cannot).
    One server command: the swap is atomic, concurrent loaders serialise on the server, a load that fails (a Lua
    error) leaves the previous library in place. Idempotent. Returns after reading the version back."""
    name = admin_conn.cmd("FUNCTION", "LOAD", "REPLACE", lua_text)
    if name != LIB_NAME:
        raise LibraryError("FUNCTION LOAD answered %r, wanted %r" % (name, LIB_NAME))
    got = admin_conn.cmd("FCALL", "streamguards_version", 0)
    if got != LIB_VERSION:
        raise LibraryError("loaded library reports version %r, the client expects %d" % (got, LIB_VERSION))
    return got


def dead_letters(conn, dlq):
    """The dead-letter reader (an operator or a tool holding XRANGE on dlq:*). A crash between the dead-letter
    XADD and the XACK of the original leaves the original pending; it is dead-lettered AGAIN, so one original id
    can appear twice. The reader dedups by (orig_stream, group, orig_id), first one wins."""
    seen, out = set(), []
    for eid, flat in conn.cmd("XRANGE", dlq, "-", "+"):
        f = pairs(flat)
        key = (f.get("orig_stream"), f.get("group"), f.get("orig_id"))
        if key in seen:
            continue
        seen.add(key)
        out.append((eid, f))
    return out
