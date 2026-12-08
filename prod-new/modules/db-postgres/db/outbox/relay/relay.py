#!/usr/bin/env python3
"""relay.py - reference outbox relay: polls the outbox table, publishes to a sink, marks AFTER the ack.

  python3 -I -B relay.py --psql-argv-json '["psql", ...]' --sink file:/path/events.jsonl --retention-seconds N
                         [--metrics-file PATH] [--once] [--batch 100] ...

Standard library only; the database is reached through one psql session (../../py/pgsession.py), as the
module's other clients do. The CONTRACT this file implements, stated once:

  DELIVERY  at least once. A row is marked published only AFTER the sink acknowledged it, in the same
            transaction that holds the row lock. A crash anywhere (before publish, between publish and mark,
            during the mark) rolls the transaction back: the row is still unpublished and is delivered
            again. The consumer sees duplicates, never a hole; `dedup_key` (the sink message id) is the
            idempotency key it must use. Exactly-once is NOT offered.
  ORDER     (1) per key: rows of one `key` are published in `seq` order, because a row is eligible only when
            no EARLIER unpublished row of its key exists (a failing or poisoned row therefore parks its own
            key and nothing else). Only the row flagged `head` (the key's earliest unpublished row, kept by the table's triggers) is
            claimable and the poll reads a partial index of heads in (txid, id) order, so a claim costs O(batch) whatever the number
            of keys and however large one key's backlog is.
            (2) eligibility only: a row becomes eligible once its inserting transaction
            is older than every transaction still open (txid < pg_snapshot_xmin), so no row BECOMES eligible
            after a row with a higher (txid, id) was claimed. That is NOT a publish order: head-of-line (one row
            per key per batch), retries and several relays make the order rows reach the sink NON-MONOTONE in
            txid and id (K/seq 1 txid 100, K/seq 2 txid 101, J txid 102 are published 100, 102, 101). A consumer
            must deduplicate by `dedup_key`, keep no txid or id high-water mark, and order only within a key.
  LIVENESS  two relays never take the same row (FOR UPDATE SKIP LOCKED); a row locked by one is skipped, not
            waited for, by the other. A row is never skipped forever: skipped rows are claimed by a later poll.
  BOUNDS    a batch is at most --batch rows (hard cap 1000) and at most --max-batch-seconds long: the row
            locks and the open transaction (which also holds back vacuum) last that long and no longer.
            A sink failure backs the row off (exponential, capped); after --max-attempts it is `poison`:
            skipped, its key parked, counted in a metric. Nothing blocks other keys.
  CLEANUP   published rows older than --retention-seconds are deleted in bounded batches; unpublished rows
            are never deleted (the predicate is in the statement; the live tests attack it).

Metrics: a Prometheus text file (--metrics-file, textfile-collector style), written atomically each loop.
"""
import argparse
import importlib.util
import json
import os
import signal
import sys
import time

_HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, os.path.join(_HERE, "..", "..", "py"))
import pgsession  # noqa: E402

HARD_BATCH_CAP = 1000

# ---- the SQL, kept as whole statements so the static check can parse them ------------------------------------
CLAIM_SQL = """SELECT json_build_object('id', o.id, 'txid', o.txid::text, 'key', o.key, 'seq', o.seq, 'topic', o.topic,
  'event_type', o.event_type, 'payload', o.payload::text, 'headers', o.headers::text, 'dedup_key', o.dedup_key,
  'attempts', o.attempts, 'created_at', o.created_at)::text
FROM outbox.outbox AS o
WHERE o.published_at IS NULL
  AND o.head
  AND o.status = 'pending'
  AND o.next_attempt_at <= now()
  AND o.txid < pg_snapshot_xmin(pg_current_snapshot())
ORDER BY o.txid, o.id
LIMIT {limit}
FOR UPDATE OF o SKIP LOCKED;"""

LOCK_SQL = """SELECT o.id FROM outbox.outbox AS o
WHERE o.id = ANY(ARRAY[{ids}]::bigint[]) AND outbox.try_lock_key(o.key);"""

MARK_SQL = """UPDATE outbox.outbox SET published_at = now()
WHERE id = ANY(ARRAY[{ids}]::bigint[]) AND published_at IS NULL;"""

FAIL_SQL = """UPDATE outbox.outbox SET attempts = attempts + 1, last_error = {error},
  next_attempt_at = now() + make_interval(secs => {delay}),
  status = CASE WHEN attempts + 1 >= {max_attempts} THEN 'poison' ELSE 'pending' END
WHERE id = {id} AND published_at IS NULL;"""

CLEANUP_SQL = """DELETE FROM outbox.outbox
WHERE id IN (SELECT d.id FROM outbox.outbox AS d
             WHERE d.published_at IS NOT NULL AND d.published_at < now() - make_interval(secs => {retention})
             ORDER BY d.published_at LIMIT {limit} FOR UPDATE SKIP LOCKED)
  AND published_at IS NOT NULL
RETURNING 1;"""

HEADLESS_SQL = """SELECT count(*) FROM (SELECT u.key FROM outbox.outbox AS u WHERE u.published_at IS NULL GROUP BY u.key HAVING NOT bool_or(u.head)) AS h;"""

STATS_SQL = """SELECT json_build_object(
  'backlog', count(*) FILTER (WHERE status = 'pending'),
  'poison', count(*) FILTER (WHERE status = 'poison'),
  'oldest_age', coalesce(extract(epoch FROM now() - min(created_at) FILTER (WHERE status = 'pending')), 0))::text
FROM outbox.outbox WHERE published_at IS NULL;"""


class SinkError(Exception):
    """The sink did not acknowledge: refused, timed out, unreachable. The row stays unpublished and backs off."""


# ---- sinks ---------------------------------------------------------------------------------------------------
class FileSink:
    """Appends one JSON line per message and fsyncs before it returns: the ack means 'it is on disk'."""

    def __init__(self, path):
        self.f = open(path, "ab", buffering=0)

    def publish(self, msg):
        self.f.write((json.dumps(msg, sort_keys=True) + "\n").encode())
        os.fsync(self.f.fileno())


class StdoutSink:
    def publish(self, msg):
        sys.stdout.write(json.dumps(msg, sort_keys=True) + "\n")
        sys.stdout.flush()


def load_sink(spec):
    """file:PATH | stdout | plugin:/abs/path/module.py:ClassName (a class taking no argument with publish(msg))."""
    if spec == "stdout":
        return StdoutSink()
    if spec.startswith("file:") and len(spec) > 5:
        return FileSink(spec[5:])
    if spec.startswith("plugin:"):
        path, _, cls = spec[7:].rpartition(":")
        if not path or not cls or not os.path.isabs(path):
            raise ValueError("plugin sink needs plugin:/absolute/path.py:ClassName")
        sp = importlib.util.spec_from_file_location("outbox_sink_plugin", path)
        mod = importlib.util.module_from_spec(sp)
        sp.loader.exec_module(mod)
        return getattr(mod, cls)()
    raise ValueError("unknown sink %r (file:PATH, stdout, plugin:/abs/file.py:Class)" % spec)


# ---- the store: the database half of the relay (one implementation over psql; the model double is model.py) ---
class PgStore:
    def __init__(self, session):
        self.s = session
        self.in_tx = False

    def claim(self, limit):
        self.s.query("BEGIN;")
        self.in_tx = True
        lines = self.s.query(CLAIM_SQL.format(limit=int(limit)))
        return [json.loads(x) for x in lines if x.startswith("{")]

    def finish(self, ok_ids, failures, max_attempts, backoff):
        """failures: [(row, error_text)]. Marks and commits in one transaction."""
        parts, busy = [], 0
        if ok_ids:
            # publishing a key's head promotes the key's next row, which takes the key's advisory lock (the same one an inserting writer
            # holds until it commits). The relay must NOT wait for a writer while holding its batch's other locks and rows: it tries each
            # key's lock and marks only the keys it got. A key whose writer is still open is left unpublished (its row is delivered again
            # on a later cycle: a duplicate, never a loss) and the rest of the batch commits. try-locks never wait, so they never deadlock.
            got = {int(x) for x in self.s.query(LOCK_SQL.format(ids=",".join(str(int(i)) for i in ok_ids))) if x.strip().isdigit()}
            busy = len(ok_ids) - len(got)
            ok_ids = [i for i in ok_ids if i in got]
            if ok_ids:
                parts.append(MARK_SQL.format(ids=",".join(str(int(i)) for i in ok_ids)))
        for row, err in failures:
            parts.append(FAIL_SQL.format(error=pgsession.lit(err[:500]), delay=float(backoff(row["attempts"])),
                                         max_attempts=int(max_attempts), id=int(row["id"])))
        if parts:
            self.s.query("\n".join(parts))
        self.s.query("COMMIT;")
        self.in_tx = False
        return busy

    def rollback(self):
        if self.in_tx:
            self.in_tx = False
            try:
                self.s.query("ROLLBACK;")
            except pgsession.PsqlError:
                pass

    def cleanup(self, retention, limit):
        lines = self.s.query("BEGIN;\n" + CLEANUP_SQL.format(retention=float(retention), limit=int(limit)) + "\nCOMMIT;")
        # psql -q hides the `DELETE n` tag, so the statement RETURNs one row per deleted row and they are counted
        return sum(1 for x in lines if x == "1")

    def headless_keys(self):
        for x in self.s.query(HEADLESS_SQL):
            if x.strip().isdigit():
                return int(x)
        raise pgsession.PsqlError("headless query returned no row")

    def stats(self):
        for x in self.s.query(STATS_SQL):
            if x.startswith("{"):
                return json.loads(x)
        raise pgsession.PsqlError("stats query returned no row")

    def close(self):
        self.rollback()
        self.s.close()


# ---- metrics -------------------------------------------------------------------------------------------------
class Metrics:
    def __init__(self):
        self.c = {"outbox_relay_published_total": 0, "outbox_relay_publish_failures_total": 0,
                  "outbox_relay_cycle_errors_total": 0, "outbox_relay_poisoned_total": 0,
                  "outbox_relay_cleaned_total": 0, "outbox_relay_key_busy_total": 0}
        self.g = {"outbox_relay_up": 1, "outbox_relay_last_cycle_timestamp_seconds": 0.0,
                  "outbox_oldest_unpublished_age_seconds": 0.0, "outbox_backlog_rows": 0, "outbox_poison_rows": 0, "outbox_headless_keys": 0}

    def render(self):
        out = []
        for k in sorted(self.c):
            out += ["# TYPE %s counter" % k, "%s %d" % (k, self.c[k])]
        for k in sorted(self.g):
            v = self.g[k]
            out += ["# TYPE %s gauge" % k, "%s %s" % (k, ("%.3f" % v) if isinstance(v, float) else v)]
        return "\n".join(out) + "\n"

    def write(self, path):
        if not path:
            return
        tmp = "%s.%d.tmp" % (path, os.getpid())
        with open(tmp, "w") as fh:
            fh.write(self.render())
        os.replace(tmp, path)


# ---- the relay -----------------------------------------------------------------------------------------------
class Relay:
    def __init__(self, store, sink, batch=100, max_attempts=10, backoff_base=1.0, backoff_cap=300.0,
                 max_batch_seconds=10.0, clock=time.monotonic):
        if not 1 <= batch <= HARD_BATCH_CAP:
            raise ValueError("--batch must be 1..%d" % HARD_BATCH_CAP)
        if max_attempts < 1:
            raise ValueError("--max-attempts must be >= 1")
        self.store, self.sink, self.batch = store, sink, batch
        self.max_attempts, self.base, self.cap = max_attempts, backoff_base, backoff_cap
        self.max_batch_seconds, self.clock = max_batch_seconds, clock
        self.m = Metrics()

    def backoff(self, attempts):
        """seconds before the next attempt of a row that has failed `attempts` times before this failure."""
        return min(self.cap, self.base * (2 ** min(attempts, 30)))

    def cycle(self):
        """One claim -> publish -> mark -> commit. Returns the number of rows claimed (0 = idle)."""
        rows = self.store.claim(self.batch)
        try:
            ok, failed, parked = [], [], set()
            t0 = self.clock()
            for r in rows:
                if r["key"] in parked:                      # an earlier row of this key failed: keep the order
                    continue
                if self.clock() - t0 > self.max_batch_seconds:
                    break                                   # bound the open transaction; the rest is next cycle
                try:
                    self.sink.publish({k: r[k] for k in ("id", "key", "seq", "topic", "event_type", "payload", "headers",
                                                          "dedup_key", "txid", "created_at")})
                except Exception as e:                      # noqa: BLE001 - any sink failure is a failed delivery
                    failed.append((r, "%s: %s" % (type(e).__name__, e)))
                    parked.add(r["key"])
                else:
                    ok.append(r["id"])
            busy = self.store.finish(ok, failed, self.max_attempts, self.backoff) or 0
        except BaseException:
            self.store.rollback()
            raise
        self.m.c["outbox_relay_published_total"] += len(ok) - busy
        self.m.c["outbox_relay_key_busy_total"] += busy
        self.m.c["outbox_relay_publish_failures_total"] += len(failed)
        self.m.c["outbox_relay_poisoned_total"] += sum(1 for r, _ in failed if r["attempts"] + 1 >= self.max_attempts)
        return len(rows)

    def refresh_stats(self):
        st = self.store.stats()
        self.m.g["outbox_backlog_rows"] = int(st["backlog"])
        self.m.g["outbox_poison_rows"] = int(st["poison"])
        self.m.g["outbox_oldest_unpublished_age_seconds"] = float(st["oldest_age"])


def main(argv):
    ap = argparse.ArgumentParser(prog="relay.py")
    ap.add_argument("--psql-argv-json", required=True)
    ap.add_argument("--sink", required=True)
    ap.add_argument("--retention-seconds", type=float, required=True, help="published rows older than this are deleted (no default: pick it against your replay and dedup windows)")
    ap.add_argument("--metrics-file", default="")
    ap.add_argument("--batch", type=int, default=100)
    ap.add_argument("--max-attempts", type=int, default=10)
    ap.add_argument("--backoff-base", type=float, default=1.0)
    ap.add_argument("--backoff-cap", type=float, default=300.0)
    ap.add_argument("--max-batch-seconds", type=float, default=10.0)
    ap.add_argument("--poll-seconds", type=float, default=1.0)
    ap.add_argument("--stats-seconds", type=float, default=5.0)
    ap.add_argument("--invariant-seconds", type=float, default=60.0, help="how often the headless-key invariant is evaluated (it reads every unpublished row)")
    ap.add_argument("--cleanup-seconds", type=float, default=60.0)
    ap.add_argument("--cleanup-batch", type=int, default=1000)
    ap.add_argument("--max-cycles", type=int, default=0, help="stop after this many claim cycles (0 = no limit); for tests and drills")
    ap.add_argument("--once", action="store_true", help="drain until a cycle claims nothing, then exit")
    a = ap.parse_args(argv)
    try:
        psql_argv = json.loads(a.psql_argv_json)
        assert isinstance(psql_argv, list) and psql_argv and all(isinstance(x, str) for x in psql_argv)
        sink = load_sink(a.sink)
    except (ValueError, AssertionError, OSError) as e:
        print("usage: %s" % e, file=sys.stderr)
        return 2
    stop = []
    for sg in (signal.SIGTERM, signal.SIGINT):
        signal.signal(sg, lambda *_: stop.append(1))

    store = None
    relay = None
    last_stats = last_clean = last_inv = float("-inf")
    fails = 0
    cycles = 0
    try:
        relay = Relay(None, sink, a.batch, a.max_attempts, a.backoff_base, a.backoff_cap, a.max_batch_seconds)
    except ValueError as e:
        print("usage: %s" % e, file=sys.stderr)
        return 2
    while not stop:
        try:
            if store is None:
                store = PgStore(pgsession.Session(psql_argv))
                relay.store = store
            n = relay.cycle()
            now = time.monotonic()
            if now - last_stats >= a.stats_seconds or a.once:
                relay.refresh_stats()
                last_stats = now
            if now - last_inv >= a.invariant_seconds:
                relay.m.g["outbox_headless_keys"] = store.headless_keys()
                last_inv = now
            if now - last_clean >= a.cleanup_seconds:
                relay.m.c["outbox_relay_cleaned_total"] += store.cleanup(a.retention_seconds, a.cleanup_batch)
                last_clean = now
            relay.m.g["outbox_relay_last_cycle_timestamp_seconds"] = time.time()
            relay.m.write(a.metrics_file)
            fails = 0
            cycles += 1
            if a.max_cycles and cycles >= a.max_cycles:
                break
            if n == 0:
                if a.once:
                    break
                time.sleep(a.poll_seconds)
        except pgsession.PsqlError as e:
            relay.m.c["outbox_relay_cycle_errors_total"] += 1
            print("relay: cycle failed: %s" % e, file=sys.stderr)
            if store is not None:
                try:
                    store.close()
                except Exception:   # noqa: BLE001
                    pass
                store = None
            relay.m.write(a.metrics_file)
            if a.once:
                return 1
            fails += 1
            time.sleep(min(30.0, 0.5 * (2 ** min(fails, 6))))
    relay.m.g["outbox_relay_up"] = 0
    relay.m.write(a.metrics_file)
    if store is not None:
        store.close()
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
