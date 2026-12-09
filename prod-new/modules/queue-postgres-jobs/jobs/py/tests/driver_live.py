"""The psycopg 3 driver against a real PostgreSQL: scripts/jobs-live.sh --drivers runs this with JOBS_DSN set (it is not a unit test:
it needs a server, so it is not named test_*). One `PASS name` / `FAIL name` line per case, the same names as go/pgx/driver_live_test.go;
the last line is `driver-lane(py): N FAIL (P PASS)`. `--child` is the worker process the killed-worker case kills."""
import os
import subprocess
import sys
import threading
import time

sys.dont_write_bytecode = True
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
import psycopg   # noqa: E402

from pgjobs.enqueue import enqueue   # noqa: E402
from pgjobs.worker import Permanent, Worker   # noqa: E402

DSN = os.environ.get("JOBS_DSN", "")


def child():
    def hang(job):
        print("claimed", flush=True)
        time.sleep(3600)
    Worker(DSN, {"k": hang}, "child", queue="drv-kill", lease_ms=2000).run()


def main():
    if "--child" in sys.argv:
        return child()
    if not DSN:
        print("JOBS_DSN is not set")
        return 2
    conn = psycopg.connect(DSN, autocommit=True)
    res = {"pass": 0, "fail": 0}

    def eq(name, got, want):
        if got == want:
            res["pass"] += 1
            print("PASS", name)
        else:
            res["fail"] += 1
            print("FAIL %s (want %r got %r)" % (name, want, got))

    def scalar(sql, *args):
        return conn.execute(sql, args).fetchone()[0]

    def until(seconds, f):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if f():
                return True
            time.sleep(0.05)
        return f()

    def run_workers(n, mk):
        stop = threading.Event()
        ws = [mk(i, stop) for i in range(n)]
        ts = [threading.Thread(target=w.run, daemon=True) for w in ws]
        for t in ts:
            t.start()

        def halt():
            stop.set()
            for t in ts:
                t.join(10)
        return halt

    conn.execute("CREATE SCHEMA drv")
    conn.execute("CREATE TABLE drv.claims (job_id bigint, attempt int, worker text, PRIMARY KEY (job_id, attempt))")

    # 1-2. transactional enqueue: rollback leaves no job, commit leaves one
    with psycopg.connect(DSN) as tx:
        enqueue(tx, "a", {"n": 1}, queue="drv-tx")
        tx.rollback()
    eq("driver-enqueue-rolled-back-leaves-no-job", scalar("SELECT count(*) FROM jobs.job WHERE queue = 'drv-tx'"), 0)
    with psycopg.connect(DSN) as tx:
        jid = enqueue(tx, "b", {"n": 2}, queue="drv-tx")
        tx.commit()
    eq("driver-enqueue-committed-leaves-one-job", (scalar("SELECT count(*) FROM jobs.job WHERE queue = 'drv-tx'"), jid is not None), (1, True))

    # 3-4. bounded attempts and unique keys
    try:
        enqueue(conn, "a", {}, queue="drv-bound", max_attempts=51)
        refused = False
    except ValueError:
        refused = True
    eq("driver-max-attempts-out-of-range-refused", refused, True)
    first = enqueue(conn, "a", {}, queue="drv-uniq", unique_key="same")
    second = enqueue(conn, "a", {}, queue="drv-uniq", unique_key="same")
    eq("driver-unique-key-refuses-duplicate", (first is not None, second is None), (True, True))

    # 5. N workers claim M jobs: each exactly once (the uniqueness record is drv.claims, PRIMARY KEY (job, attempt))
    conn.execute("SELECT count(jobs.enqueue('drv-conc', 'k', jsonb_build_object('n', g))) FROM generate_series(1, 200) g")
    errors = []
    lock = threading.Lock()

    def mk_conc(i, stop):
        owner = "w%d" % i

        def handler(job):
            try:
                with psycopg.connect(DSN, autocommit=True) as c:
                    c.execute("INSERT INTO drv.claims VALUES (%s, %s, %s)", (job.id, job.attempt, owner))
            except Exception as e:   # noqa: BLE001
                with lock:
                    errors.append(e)
                raise
        return Worker(DSN, {"k": handler}, owner, queue="drv-conc", stop=stop, poll_s=0.2)
    halt = run_workers(8, mk_conc)
    until(60, lambda: scalar("SELECT count(*) FROM jobs.job WHERE queue = 'drv-conc' AND state = 'done'") == 200)
    halt()
    eq("driver-concurrent-claims-exactly-once",
       scalar("SELECT count(*) || '/' || count(DISTINCT job_id) || '/' || max(attempt) || '/' || (count(DISTINCT worker) > 1) FROM drv.claims") + "/%d" % len(errors),
       "200/200/1/true/0")
    eq("driver-concurrent-all-done", scalar("SELECT count(*) FROM jobs.job WHERE queue = 'drv-conc' AND state = 'done' AND attempts = 1"), 200)

    # 6. a worker PROCESS killed mid-run: not re-delivered before its lease expires, re-delivered after
    conn.execute("SELECT jobs.enqueue('drv-kill', 'k')")
    proc = subprocess.Popen([sys.executable, "-B", os.path.abspath(__file__), "--child"], stdout=subprocess.PIPE, text=True, env=dict(os.environ))
    claimed = proc.stdout.readline().strip() == "claimed"
    proc.kill()
    proc.wait()
    killed_at = time.monotonic()
    eq("driver-killed-worker-held-the-job", claimed, True)
    delivered = []

    def survivor_handler(job):
        conn_h.execute("INSERT INTO drv.claims VALUES (%s, %s, 'survivor')", (job.id, job.attempt))
        delivered.append(job.attempt)
    conn_h = psycopg.connect(DSN, autocommit=True)
    halt = run_workers(1, lambda i, stop: Worker(DSN, {"k": survivor_handler}, "survivor", queue="drv-kill", lease_ms=30000, stop=stop, poll_s=0.2, reap_every_s=0.2))
    time.sleep(0.7)   # the killed worker's lease (2 s, last renewed up to 0.7 s before the kill) cannot have expired yet
    eq("driver-killed-job-not-redelivered-before-lease-expiry", len(delivered), 0)
    ok = until(8, lambda: len(delivered) == 1)
    late = time.monotonic() - killed_at
    until(3, lambda: scalar("SELECT state FROM jobs.job WHERE queue = 'drv-kill'") == "done")
    halt()
    conn_h.close()
    eq("driver-killed-job-redelivered-after-lease", (ok, late > 0.7, scalar("SELECT state || attempts FROM jobs.job WHERE queue = 'drv-kill'")), (True, True, "done2"))

    # 7. a stale attempt cannot finish (the fence is owner AND attempt)
    conn.execute("SELECT jobs.enqueue('drv-fence', 'k')")
    conn.execute("SELECT id FROM jobs.claim('drv-fence', 'same', interval '1 second', 1)")
    time.sleep(1.3)
    conn.execute("SELECT count(*) FROM jobs.reap()")
    conn.execute("SELECT id FROM jobs.claim('drv-fence', 'same', interval '30 seconds', 1)")
    eq("driver-stale-attempt-complete-refused", scalar("SELECT jobs.complete(id, 'same', 1) FROM jobs.job WHERE queue = 'drv-fence'"), False)
    eq("driver-current-attempt-completes", scalar("SELECT jobs.complete(id, 'same', 2) FROM jobs.job WHERE queue = 'drv-fence'"), True)

    # 8-9. max attempts -> dead (the worker's own backoff, shortened); a Permanent error -> dead at once
    conn.execute("SELECT jobs.enqueue('drv-dead', 'k', '{}', now(), 0::smallint, 2)")
    conn.execute("SELECT jobs.enqueue('drv-perm', 'p')")

    def boom(job):
        raise RuntimeError("boom %d" % job.attempt)
    halt = run_workers(1, lambda i, stop: Worker(DSN, {"k": boom}, "failer", queue="drv-dead", stop=stop, poll_s=0.1, backoff_base_ms=2, backoff_cap_ms=10))
    until(10, lambda: scalar("SELECT state FROM jobs.job WHERE queue = 'drv-dead'") == "dead")
    halt()
    got = conn.execute("SELECT state, attempts, last_error FROM jobs.job WHERE queue = 'drv-dead'").fetchone()
    eq("driver-max-attempts-dead", (got[0], got[1], "boom 2" in got[2]), ("dead", 2, True))

    def bad(job):
        raise Permanent("bad input")
    halt = run_workers(1, lambda i, stop: Worker(DSN, {"p": bad}, "perm", queue="drv-perm", stop=stop, poll_s=0.1))
    until(10, lambda: scalar("SELECT state FROM jobs.job WHERE queue = 'drv-perm'") == "dead")
    halt()
    eq("driver-permanent-error-dead-at-once", scalar("SELECT state || '/' || attempts FROM jobs.job WHERE queue = 'drv-perm'"), "dead/1")

    print("driver-lane(py): %d FAIL (%d PASS)" % (res["fail"], res["pass"]))
    return 1 if res["fail"] else 0


if __name__ == "__main__":
    sys.exit(main())
