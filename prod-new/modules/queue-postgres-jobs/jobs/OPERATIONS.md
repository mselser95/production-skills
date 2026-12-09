# Operating the Postgres job queue

## Lease and heartbeat sizing

A claim leases the job for `lease`. A worker beats every `lease / 3` (`heartbeat_interval`, three beats per lease, so two can
be lost). Size the lease from the handler's **p99 wall time x 2, floored at 30 s**, then rely on the heartbeat for the tail:
the lease only has to outlive a *crashed* worker's silence you are willing to wait, not the longest job. Trade-off, stated
as numbers: lease 30 s means a crashed worker's job is re-delivered 30-40 s after the crash (the reaper runs every 10 s);
lease 5 min means 5 min of delay per crash but 10x fewer heartbeat writes. Each heartbeat is one row update; at 1 000 running
jobs and a 30 s lease that is about 100 updates/s of bloat. A lease shorter than the longest GC pause or network stall of a
worker gives spurious expiries (`JobsLeaseExpiryRate`). Never hold the claim's transaction open while the handler runs:
claim, heartbeat, complete and fail are each autocommit statements.

## What happens on a worker crash

The worker dies holding a job in `running`. Nothing happens until its `lease_until` passes; then the next `jobs.reap()` (every
worker runs it every 10 s) moves the job to `ready` (or to `dead` when its attempts are used up), `last_error` says `lease
expired`, and another worker claims it with `attempt + 1`. The dead worker's late `complete` (a paused process that wakes up)
matches no row: `(owner, attempt)` is a fencing token. Its side effects may have happened: the handler is idempotent.
`attempts` is counted at claim, so a job that crashes its worker every time dies after `max_attempts` crashes instead of
looping.

## Retries, poison jobs and the dead state

A failed job goes back to `ready` after a **jittered exponential backoff**: ceiling `min(1 h, 5 s x 2^(attempt-1))`, delay uniform in
`[ceiling/2, ceiling)`, computed by the worker (`backoff.py`, `backoff.go`; same milliseconds for the same input). Attempts are
always finite (`max_attempts` 1..50, a CHECK; `attempts <= max_attempts` is a CHECK). The last failure, a non-retryable error
(`Permanent(err)` / `p_retryable = false`) or a last expired lease makes the job `dead`: it stays in the table with `last_error`,
is never claimed, and fires `JobsDeadJobs`. A poison job (always fails) is dead after at most `max_attempts` runs and cannot
block others, because claim takes the next ready job and the failed one waits for its `run_at`. To retry after the fix:
`SELECT jobs.requeue(id)` (resets attempts). Look first: `SELECT id, kind, attempts, last_error FROM jobs.job WHERE state = 'dead'`.

## Ordering

**Not guaranteed.** Claim order is `priority DESC, run_at, id`, but with several workers two jobs enqueued in order can finish
in either order, a retried job re-enters behind later ones, and `claim` with `p_limit > 1` returns its rows unordered. If you
need order per key: (1) give that key one queue and run **one worker** for it (and claim with limit 1), accepting its
throughput; (2) or make handlers order-independent (carry a version, ignore a stale one); (3) or use broker-kafka (per-key
partition order). Do not rely on `id`: identities are handed out at insert, not at commit.

## LISTEN/NOTIFY is a hint

`jobs.enqueue` sends `NOTIFY jobs, <queue>` (delivered on commit only; a rollback sends nothing). Workers `LISTEN jobs` to wake early
and **poll every 5 s regardless**: a notification can be lost (a reconnect, a restart, a full queue of 8 GB of notifications), and
it carries no job. Nothing reads a notification as the truth. A commit that sent a notification takes a global lock at commit time,
so it serialises commits across the database at high rates: above a few hundred enqueues/s remove the `pg_notify` line from
`jobs.enqueue` and accept up to 5 s of latency.

## Bloat and vacuum

A hot queue table is the worst case for MVCC: every job is updated 2-3 times (claim, heartbeats, complete), each update leaves a
dead version, and the indexes on `state` columns forbid HOT updates. What is done: `fillfactor 70`; per-table autovacuum triggered by
2 000 dead rows, not 20 % of the table, with a low cost delay; partial indexes so only ready, running and finished rows are indexed
(small); retention deletes finished jobs in batches. What you do:
- Run `SELECT jobs.purge(interval '7 days', interval '30 days', 1000)` from a timer **until it returns 0**, one short transaction per
  call. Never one `DELETE` of millions: it bloats and blocks vacuum. Finished `done` rows are rarely needed; keep `dead` longer.
- Watch `pg_stat_user_tables.n_dead_tup` for `jobs.job`; above 50 000 for long, find the blocker: a long transaction or an idle
  `idle in transaction` session holds back the xmin horizon (`SELECT pid, state, xact_start FROM pg_stat_activity ORDER BY xact_start`)
  and vacuum cannot remove anything newer. This is the usual cause, not autovacuum settings.
- Never `VACUUM FULL` or `CLUSTER` it (an ACCESS EXCLUSIVE lock stops every worker); `pg_repack` or a partition swap if you must.
- Beyond roughly 50 million rows or 500 jobs/s: **partition by `created_at`** (daily or weekly) and drop whole partitions instead of
  deleting. Partitioning needs the partition key in every unique index (the identity primary key and `job_unique_key_idx` then
  include `created_at`; the unique-key guarantee becomes per partition: pick the partition width wider than your longest-lived
  key). That change is a migration with downtime thinking, which is why it is a reversal trigger and not the default.
- `jobs.ready_age` scans the ready entries of `job_claim_idx`: its cost is the backlog. Scrape it every 30 s. Many far-future
  scheduled jobs on one queue sit in the same index and the claim scans past them within a priority: keep large future
  schedules in their own queue.

## Alerts

Metric names and who emits them are in `observability/required-metrics.txt`. Tests: `promtool test rules`.

### JobsOldestReadyAgeHigh
The oldest ready job has waited over 300 s. Workers are down, too few, or slower than arrivals. Check `jobs.ready_age`, worker count,
handler p99. Add workers only if the table is not the bottleneck (claim p99, vacuum).

### JobsOldestReadyAgeCritical
Over 900 s: users see it. Same steps, then shed load (pause producers) or raise worker count now.

### JobsDeadJobs
A job exhausted its attempts or failed permanently. Read `last_error`; fix the cause; `jobs.requeue(id)`. Dead jobs are never lost
silently, but never read again unless you look.

### JobsDeadRateHigh
More than 20 dead jobs in 15 min: a deploy broke a handler or a dependency is down. Stop the bleed (roll back, or pause the queue's workers) before requeueing.

### JobsLeaseExpiryRate
Leases keep expiring: workers crash (OOM, deploys without draining), hang, or the lease is shorter than the work between heartbeats.
Check worker restarts, then the `jobs_handler_seconds` p99 against the lease.

### JobsMetricsAbsent
The collector or the exporter is down, so none of the other alerts can fire. Fix this first.
