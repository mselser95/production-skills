# Outbox runbook

One section per alert in `../../observability/alerts/outbox.rules.yml`; the section title is the alert name (the alert's `runbook`
annotation points at it). The relay publishes the `outbox_*` series to a text file (`relay.py --metrics-file`);
`pg_stat_user_tables_*` come from the database exporter. SQL below runs as the relay role or a superuser; the
application role cannot read the table.

First look, for any of them:

```sql
SELECT status, count(*), min(created_at) AS oldest, max(attempts) AS most_attempts
FROM outbox.outbox WHERE published_at IS NULL GROUP BY status;
```

## OutboxLagHigh

The oldest pending row has waited more than 60 s for 5 minutes. Causes, most to least common:

1. A long transaction somewhere in the database. The relay only reads rows whose inserting transaction is older than
   every transaction still open (the horizon rule; a row newer than an open transaction could otherwise overtake an
   earlier id that has not committed yet). So ONE transaction left open anywhere stalls publishing of everything
   newer. Find it with the column that answers "what stalls the outbox": `backend_xid`, the transaction id a session holds once it has written (the relay's horizon is the oldest of them):
   `SELECT pid, age(backend_xid) AS xid_age, xact_start, state, left(query, 80) FROM pg_stat_activity WHERE backend_xid IS NOT NULL ORDER BY age(backend_xid) DESC LIMIT 5;`
   A session that only READS inside a long transaction has no `backend_xid` and does NOT stall publishing; it holds `backend_xmin` (a snapshot), which holds back vacuum (see OutboxTableBloat), not the relay.
   Also check prepared transactions: `SELECT * FROM pg_prepared_xacts;`. End the offender (or roll back the
   prepared transaction) and the lag drains by itself. The existing alert PostgresLongRunningTransaction usually
   fires with it.
2. The sink is slow or refusing: see OutboxPublishFailing.
3. The relay is slower than the writers: raise `--batch` (hard cap 1000) or run a second relay (it takes other rows;
   per-key order holds). One event per key per batch is published (head-of-line), so a single hot key is bounded by
   the cycle rate, not the batch size.
4. A poisoned row parks its key and later events of that key wait behind it: see OutboxPoisonRows.

## OutboxBacklogHigh

More than 10000 pending rows for 10 minutes. Same causes as the lag alert; this one fires when many rows are waiting
even if the oldest is recent (a burst the relay is not draining). Check the relay's `outbox_relay_published_total`
rate against the insert rate; add a relay or raise the batch. A backlog with a flat published rate and a high lag is a
stall (see above), not a throughput problem.

## OutboxRelayNotRunning

No relay has completed a loop for 120 s, the relay wrote `outbox_relay_up 0` (a graceful stop), or the series is absent
for 2 minutes (the collector, the file or the relay is gone). No event is leaving the outbox; the application keeps
writing and the table grows, so act before the disk does. Start the relay; it resumes from the table, nothing is lost
(rows stay unpublished until the sink acknowledged them). A relay killed mid-batch re-delivers that batch (same
`dedup_key`): consumers must be idempotent. If the process is up but the file is stale, read its stderr: a failing
database connection is retried with backoff and counted in `outbox_relay_cycle_errors_total`.

Scaling the relay to zero on purpose: first publish `outbox_relay_expected 0` (a line in a text file of the textfile collector, or a
recording rule) so this alert stays quiet, and delete it when you scale back up. A relay that stops with rows waiting and no such
declaration pages, because nothing else would tell you.

## OutboxPublishFailing

The sink has refused deliveries for 10 minutes (`rate(outbox_relay_publish_failures_total[5m]) > 0`). Each failed
row backs off exponentially (`--backoff-base`, capped by `--backoff-cap`) and after `--max-attempts` becomes poison.
Check the sink first (broker reachable, credentials, a topic that does not exist, a message over the broker's size
limit). When the sink recovers, the backed-off rows are retried on their own; nothing needs requeueing unless they
already went poison.

## OutboxKeyBusy

The relay published a key's head and then found the key's writer still open (the writer holds the key's advisory lock from its insert to its
commit), so it could not mark the row: the row is delivered AGAIN after the key's backoff (1 s, doubling per consecutive busy mark of the key to
30 s: `--busy-backoff-base`, `--busy-backoff-cap`; the delay is written to the row's `next_attempt_at`, so every relay honours it and a relay
restart forgets only the doubling), with the same `dedup_key`: a duplicate for the consumer, never a loss. A few busy marks are a writer that
was open for milliseconds; a SUSTAINED rate is a writer that does not commit. Who holds the key (superuser or a role that may read
`pg_stat_activity`; the key's lock id is `outbox.key_lock_id('<key>')`, an advisory lock is `classid` = its high 32 bits and `objid` = its low 32 bits):

```sql
SELECT a.pid, a.usename, a.application_name, a.state, now() - a.xact_start AS open_for, left(a.query, 80) AS last_query
FROM pg_locks AS l JOIN pg_stat_activity AS a ON a.pid = l.pid
CROSS JOIN (SELECT outbox.key_lock_id('<key>') AS k) AS x
WHERE l.locktype = 'advisory' AND l.objsubid = 1 AND l.granted
  AND l.classid::bigint = (x.k >> 32) & 4294967295 AND l.objid::bigint = x.k & 4294967295;
```

A holder that is not the application's writer role or the relay (any other `usename`) took the key's lock with an advisory-lock built-in it should not be able to call: check the ACL of the built-ins (README, "Who can hold a key's lock"). `state = 'idle in transaction'` with a large `open_for` is an application that inserted its event and never committed (a stuck request, a leaked
connection, a debugger): the writer's own `idle_in_transaction_session_timeout` should end it; end it now with `SELECT pg_terminate_backend(<pid>)`
(its business transaction rolls back with it: that is the point of the outbox). The writers of that key queue behind it (their `lock_timeout` is 2 s),
and every later event of the key waits behind the duplicated head. If the key is held by the RELAY's own backend (`application_name` of the relay)
the mark is in flight: it ends with its transaction.

## OutboxInvariantProbeSkipped

The headless-key probe (see OutboxHeadlessKeys) reads every unpublished row; it runs every `--invariant-seconds` under its own statement timeout
(`--invariant-timeout-seconds`, 5 s) and a probe that hits it is skipped and counted, never a failed cycle. Measured at 200000 unpublished rows it
takes about 100 ms (README, "The headless probe"), so it exceeding 5 s means the table is far larger than that or the server is starved: check
`SELECT count(*) FROM outbox.outbox WHERE published_at IS NULL`, the backlog alerts, and the host. Until it runs again `outbox_headless_keys` keeps its
last value, so OutboxHeadlessKeys cannot be trusted: run the probe query of that section by hand.

## An existing index is not the one a migration file creates

Not an alert: the runner's refusal `an index named <schema>.<name> exists and is valid but is NOT the one this file creates`. A no-transaction
migration builds its index CONCURRENTLY; if a valid index of that name already exists (a run that died after the build, or a hand-made one) the
runner records the file instead of building again, but only when the existing definition is what the file would create. The comparison is the
server's own: the file's statement is built on an empty scratch copy of the table (one rolled-back transaction) and both definitions are compared as `pg_get_indexdef` prints them,
so spelling differences (an implicit `USING btree`, default operator classes, `ASC NULLS LAST`, quoting, case, the cast and parentheses of a predicate)
are not differences; a different column, order, predicate, uniqueness, access method, operator class, collation, `INCLUDE` or storage parameter is.
The refusal prints both definitions. The way out, as the index's owner (the migrator):

```sql
SELECT pg_get_indexdef('<schema>.<name>'::regclass);        -- compare with the file
DROP INDEX CONCURRENTLY <schema>.<name>;                     -- the file's index is then built by the next run
```

then run the migration again, or keep the existing index and change the file's index NAME (a new name builds a new index; drop the old one when no query needs it).
Nothing was recorded by the refused run.

## OutboxPoisonRows

At least one row exhausted its attempts. It is skipped, and every later event of the SAME key waits behind it
(per-key order); other keys flow. Look at it:

```sql
SELECT id, key, seq, topic, attempts, last_error, created_at FROM outbox.outbox WHERE status = 'poison' ORDER BY id;
```

- Fixed the cause (the sink, a schema, a size limit): requeue it with a bookkeeping update as the relay role:
  `UPDATE outbox.outbox SET status = 'pending', attempts = 0, next_attempt_at = now(), last_error = NULL WHERE id = <id>;`
- The event must be dropped: DISCARD it by marking it published (`UPDATE outbox.outbox SET published_at = now(), last_error = 'discarded by <who>: <why>' WHERE id = <id>;`).
  The cleanup deletes it after the retention. A DELETE of an unpublished row is refused by the table on purpose.
  Discarding event N of a key leaves a gap in that key's `seq`; consumers that require contiguous seq must be told.

## OutboxHeadlessKeys

A key has unpublished rows and none of them is flagged `head`, so the relay never claims it. The table's triggers and the key lock keep
this from happening (the live stress and race cases attack it); if it fires, something bypassed them (a superuser with
`session_replication_role = replica`, a restore, a direct edit of `head`). Find the keys (it reads every unpublished row: the cost is one
scan of the unpublished rows, about 100 ms at 200000 of them; the relay runs it only every `--invariant-seconds` and under its own timeout, see OutboxInvariantProbeSkipped):

```sql
SELECT u.key, count(*) AS unpublished, min(u.seq) AS first_seq
FROM outbox.outbox AS u WHERE u.published_at IS NULL GROUP BY u.key HAVING NOT bool_or(u.head);
```

Repair, one key at a time, as `app_migrator` (the table owner: the relay role cannot set `head`), under the key's lock so no writer or
publish interleaves; it promotes the key's earliest unpublished row:

```sql
BEGIN;
SELECT outbox.lock_key('<key>');
UPDATE outbox.outbox SET head = true
 WHERE id = (SELECT n.id FROM outbox.outbox AS n WHERE n.key = '<key>' AND n.published_at IS NULL ORDER BY n.seq LIMIT 1);
COMMIT;
```

Then find out what bypassed the triggers before it happens again.

## OutboxTableBloat

More than 10% of `outbox.outbox` is dead tuples for 15 minutes. Every published row is an update (a new row version,
and new entries in the full indexes: `published_at` is in an index predicate, so the update is not HOT) and later a
delete; the table makes dead tuples by design and relies on autovacuum running at a small dead fraction (storage
options in migration 0001). Check that autovacuum is reaching it: `SELECT last_autovacuum, n_dead_tup, n_live_tup FROM pg_stat_user_tables WHERE schemaname = 'outbox';`
Causes: anything holding the vacuum horizon back (`backend_xmin` of a long transaction even if it only reads, a prepared transaction, a replication slot's xmin: `SELECT slot_name, xmin, catalog_xmin FROM pg_replication_slots;`), so vacuum runs but removes
nothing (see OutboxLagHigh, same cause); the cleanup is not running (is the relay up? is `--retention-seconds` too large
for the write rate?); autovacuum workers are all busy (`autovacuum_max_workers`) or the cost limit throttles the table
(lower `autovacuum_vacuum_cost_delay` on it further). Do NOT `VACUUM FULL` a busy outbox: it takes an ACCESS EXCLUSIVE
lock and every writer waits. When the table is permanently large, partition it by `created_at` and drop whole
partitions (not built here; see the README).
