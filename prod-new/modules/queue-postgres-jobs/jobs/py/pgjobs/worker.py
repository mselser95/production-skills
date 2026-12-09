"""A worker: reap, claim, run the handler under a heartbeat, complete or fail. At-least-once: a handler may run more than once
for one job (a crash, an expired lease), so handlers must be idempotent. LISTEN only shortens the wait; the poll is the truth.
Not proven hermetically (psycopg is not in the hermetic image); the protocol it calls is proven live."""
import logging
import random
import threading
import time

import psycopg

from . import backoff, lease

log = logging.getLogger("pgjobs")
POLL_S = 5.0                 # the worker polls at least this often, whatever LISTEN says
REAP_EVERY_S = 10.0


class Worker:
    def __init__(self, conninfo, handlers, owner, queue="default", lease_ms=60_000, stop=None):
        self.conninfo, self.handlers, self.owner, self.queue = conninfo, handlers, owner, queue
        self.lease_ms, self.stop = lease_ms, stop or threading.Event()
        self.lease_s = "%d milliseconds" % lease_ms

    def run(self):
        with psycopg.connect(self.conninfo, autocommit=True) as conn:
            conn.execute("LISTEN jobs")
            last_reap = -REAP_EVERY_S
            while not self.stop.is_set():
                if self._due(last_reap):
                    for _id, q, st in conn.execute("SELECT job_id, job_queue, new_state FROM jobs.reap()").fetchall():
                        log.warning("lease expired job=%s queue=%s -> %s", _id, q, st)   # count: jobs_lease_expired_total
                    last_reap = self._now()
                job = conn.execute("SELECT id, kind, payload, attempts FROM jobs.claim(%s, %s, %s::interval, 1)",
                                   (self.queue, self.owner, self.lease_s)).fetchone()
                if job is None:
                    for _ in conn.notifies(timeout=POLL_S, stop_after=1):   # a hint: a missed one costs one POLL_S
                        pass
                    continue
                self._run_job(conn, *job)

    def _run_job(self, conn, job_id, kind, payload, attempt):
        lost = threading.Event()
        done = threading.Event()
        beat = threading.Thread(target=self._heartbeat, args=(job_id, attempt, done, lost), daemon=True)
        beat.start()
        try:
            self.handlers[kind](payload)
            err = None
        except Exception as e:          # noqa: BLE001 - any handler failure is a retry
            err = e
        finally:
            done.set()
            beat.join()
        if lost.is_set():
            log.warning("lease lost job=%s: result discarded", job_id)
            return
        if err is None:
            if not conn.execute("SELECT jobs.complete(%s, %s, %s)", (job_id, self.owner, attempt)).fetchone()[0]:
                log.warning("lease lost at complete job=%s", job_id)
            return
        delay = backoff.delay_ms(attempt, random.randrange(backoff.PPM))
        state = conn.execute("SELECT jobs.fail(%s, %s, %s, %s, %s::interval)",
                             (job_id, self.owner, attempt, repr(err), "%d milliseconds" % delay)).fetchone()[0]
        if state == "dead":
            log.error("job dead id=%s kind=%s: %r", job_id, kind, err)           # count: jobs_dead_total

    def _heartbeat(self, job_id, attempt, done, lost):
        with psycopg.connect(self.conninfo, autocommit=True) as c:             # its own connection: the handler may hold the other
            while not done.wait(lease.heartbeat_interval_ms(self.lease_ms) / 1000.0):
                ok = c.execute("SELECT jobs.heartbeat(%s, %s, %s, %s::interval)",
                               (job_id, self.owner, attempt, self.lease_s)).fetchone()[0]
                if not ok:
                    lost.set()
                    return

    @staticmethod
    def _now():
        return time.monotonic()

    def _due(self, last):
        return self._now() - last >= REAP_EVERY_S
