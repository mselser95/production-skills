# Postgres job queue (`queue-postgres-jobs`)

A durable background-job queue in the database you already run. For a team that has Postgres and does not want to run, pay
for and monitor a broker yet. The whole protocol is nine SQL functions (`migrations/0002`); the Go (pgx) and Python (psycopg 3)
code only call them.

## When to use it, and when to move to a broker

Use it when jobs are created by a business write that must not be lost or half-done ("charge the card AND send the receipt"),
volume is modest, and one team owns producers and consumers. The decisive advantage is **transactional enqueue**: the job is
inserted in the same transaction as the business row, so there is no dual write (a broker publish after a commit can be lost;
a publish before it can announce a change that never happened). A broker cannot give you that without an outbox.

**Reversal triggers** - move the queue to `broker-sqs` (one consumer group, managed, no ops) or `broker-kafka` (fan-out, ordering
per key, replay) when ANY of these holds. The numbers are starting points from the cost model (each job is about three row
writes and their WAL, plus index maintenance); measure on your hardware before and after.

| Trigger | Move to |
|---|---|
| Sustained above **500 jobs/s** on one queue (claim + complete is ~3 writes per job), or the queue's WAL is more than a quarter of the cluster's | broker-sqs |
| More than **100 worker processes** polling (each holds a connection; 100 idle pollers at 5 s is 20 queries/s of pure overhead) | broker-sqs |
| The **same event must reach several independent consumers**, or must be replayed from history | broker-kafka |
| **Per-key ordering** is a requirement at scale (this queue gives none, below) | broker-kafka |
| `jobs.job` autovacuum cannot keep up: dead tuples stay above **50 000**, or `oldest_ready_age` alerts while workers are idle | partition (OPERATIONS.md), then a broker |
| Producers or consumers are in **another team or another database** | a broker (a shared table is a shared schema) |

Do not use it for: high-throughput event streams, fan-out, replay, payloads over a few KB (store a reference), cross-database work.

## The delivery guarantee

**At-least-once.** A job that was enqueued in a committed transaction is run **one or more times**, never zero (until it is
`dead`, which is visible and alerted). It can run twice when a worker finishes the work and dies before `complete`, when the lease
expires while the handler is still running, or when `complete` loses a race with the reaper. **Exactly-once is not offered**:
the side effect of a handler (an HTTP call, an email, a payment) happens outside this database, and no protocol between two
systems that can each fail independently makes "did it happen" and "is it recorded" atomic. The honest contract is: the
queue guarantees the job is not lost; **the handler must be idempotent** (a natural key, an idempotency key sent to the
downstream, or a dedup row written in the same transaction as its effect). `complete` is fenced by `(owner, attempt)`, so a
worker that lost its lease cannot mark the job done or overwrite the current attempt's outcome - but its side effects may
already have happened.

## What is in here

```
jobs/migrations/0001_jobs_schema.sql      table, partial indexes, state guard trigger, storage settings
jobs/migrations/0002_jobs_functions.sql   enqueue claim heartbeat complete fail reap requeue purge, view ready_age
jobs/go/core/                             backoff, state machine, lease decisions: pure, stdlib only, tested
jobs/go/pgx/                              Enqueue + Worker over pgx v5 (go.mod/go.sum pinned; built and run by the driver lane)
jobs/py/pgjobs/  jobs/py/requirements.txt   backoff.py state.py lease.py (pure) + enqueue.py worker.py (psycopg 3, hashes pinned)
jobs/vectors/  jobs/properties.tsv        shared vectors and the property names both languages prove
jobs/observability/                       alerts + alert tests + required metrics
scripts/jobs-check.sh                     the module check (rules in jobs_check.py)
scripts/jobs-live.sh                      the live lane on the pinned Postgres image; --drivers runs both drivers against it
scripts/jobs-drivers-fetch.sh             the one networked step: fills the offline Go and pip caches, verified by go.sum and hashes
scripts/tests/jobs-selftest.sh            proves the check and the properties can fail
```

Migrations are plain `NNNN_snake_case.sql`: apply them with your migration tool (goose, flyway, dbmate, `db/py/migrate.py` of
db-postgres is outbox-specific). Grant the application role `USAGE` on schema `jobs` and `EXECUTE` on the functions only; it
needs no table privileges. Keep the same Postgres image as `db/image.lock`.

## Use

```python
with conn.transaction():                       # the business write and the job: one transaction
    conn.execute("INSERT INTO orders ...")
    enqueue(conn, "send_receipt", {"order": 42}, unique_key="receipt:42")
```

```go
tx, _ := pool.Begin(ctx)
// ... business write on tx ...
_, err := pgx.Enqueue(ctx, tx, "send_receipt", map[string]any{"order": 42}, pgx.EnqueueOptions{UniqueKey: &key})
```

Options: `queue`, `run_at` (scheduled), `priority` (-100..100, higher first), `max_attempts` (1..50, always finite), `unique_key`
(refuses a second ACTIVE job - ready or running - with the same key in the queue; free again once done or dead).

## What the live lane proves (scripts/jobs-live.sh)

Eight concurrent workers claim 400 jobs and a uniqueness record (primary key job, attempt) shows each exactly once; a worker
killed mid-run is re-delivered only after its lease expires and its late `complete` is refused; a rolled-back enqueue leaves
no job; max attempts, a non-retryable error and an expired last lease all end `dead`; a unique key refuses a duplicate; a
scheduled job is not claimed before `run_at`; priority order; the state guard; heartbeat; retention in batches; NOTIFY only on
commit; the claim reads `job_claim_idx` (EXPLAIN and the index's scan counter).

## The driver lane (scripts/jobs-live.sh --drivers)

The pgx and the psycopg driver are built and run against the same pinned server: `go build`, `go vet -tags live`, `compileall`, an
import, then 13 `driver-*` cases per driver under the same names: enqueue rolled back leaves no job, 8 workers claim 200 jobs exactly
once each, a worker PROCESS killed mid-run is re-delivered only after its lease expires, a stale attempt cannot finish, max attempts and
a permanent error end `dead`, a unique key refuses a duplicate. Dependencies are pinned and verified: pgx v5.13.0 with `go.sum`,
psycopg 3.3.10 with sha256 hashes in `jobs/py/requirements.txt` (CPython 3.14, Linux x86_64 and aarch64). `scripts/jobs-drivers-fetch.sh`
is the only step with network (`go mod download` against `go.sum`, `pip download --require-hashes`; it also warms the Go build cache,
a cold pgx build is 40 s); the lane then runs offline, its containers sharing only the server's loopback. Set `JOBS_DRIVER_IMAGE`
(an image with Go 1.25+ and Python 3.14, by digest or image id) and optionally `JOBS_DRIVER_CACHE`.
