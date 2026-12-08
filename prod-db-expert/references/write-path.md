<!-- sql-parse -->
# Write-path performance (PostgreSQL 18)

Reads are tuned by reducing work per query; writes by reducing round trips, index maintenance, WAL volume and lock time. Evidence first:
`EXPLAIN (ANALYZE, BUFFERS, WAL)` inside `BEGIN ... ROLLBACK` as `app_rw`, plus `wal_bytes` and `calls` in `public.pg_stat_statements`.

## Playbook A: row-at-a-time inserts or updates are the cost

Symptom: high `calls`, low `mean_exec_time`, high total time on `INSERT`/`UPDATE`; throughput scales with connection count, not with batch size.
Evidence: `calls` and `rows` in `pg_stat_statements` (rows per call near 1); client-side trace of one statement per row.
Read: time per row is dominated by the round trip, the commit flush and per-statement parse, not by the table.
Fixes, ranked cheapest first:
1. Batch inside one transaction: one commit per few hundred or thousand rows (the flush at commit is paid once).
2. One multi-row statement: `INSERT INTO t (a, b) SELECT * FROM unnest($1::int[], $2::text[]);` sends two arrays instead of 2N parameters and keeps one cached plan.
3. `COPY t (a, b) FROM STDIN` (binary or text) for loads: lowest per-row overhead; it bypasses per-statement planning, but triggers, constraints and indexes still run.
4. Relax durability for a statement that can be replayed: `SET LOCAL synchronous_commit = off;` loses at most the last commits on a crash, never corrupts. Never for money or anything the caller was already told succeeded.
Risks: a batch that fails rolls back whole; size batches so a retry is cheap, and make the batch idempotent (`ON CONFLICT`, or a natural key).
Prove: rows per second and `wal_bytes` per row at batch sizes 1, 100, 1000 under the same load; past a knee (often a few thousand) bigger batches add lock time and memory, not speed.
Stop: when the flush is no longer the dominant wait (`WALSync`, `WALWrite` wait events gone); then the limit is WAL bandwidth or index count, see D.

## Playbook B: upsert is slow or bloats the table

Symptom: `INSERT ... ON CONFLICT` slower than expected, sequences burning numbers, dead tuples climbing on a table that is mostly updated.
Evidence: `EXPLAIN (ANALYZE, BUFFERS, WAL)` shows `Conflict Resolution` and `Tuples Inserted` versus `Conflicting Tuples`; `n_dead_tup`, `n_tup_hot_upd` in `pg_stat_user_tables`.
Read: every attempt that conflicts still consumed a sequence value and did an index probe; `DO UPDATE` writes a new row version even when nothing changed.
```sql
INSERT INTO app.stock (sku, qty) VALUES ($1, $2)
ON CONFLICT (sku) DO UPDATE SET qty = EXCLUDED.qty
WHERE app.stock.qty IS DISTINCT FROM EXCLUDED.qty;
```
The `WHERE` makes an unchanged row skip the update: no new row version, no index entries. It still locks the row. Observed on PostgreSQL 18.7, 2026-12-08 (`EXPLAIN (ANALYZE, WAL)`, one unchanged
row): with the guard `Rows Removed by Conflict Filter: 1` and `WAL: records=1 bytes=54` (the row lock); without it `records=2 bytes=122` (a new version); `DO NOTHING` wrote no WAL. So the guard cuts
WAL and bloat, it does not remove all writes. Fixes ranked: add the no-op guard; use `DO NOTHING` when losing the race is fine; if conflicts are the common case, split into an `UPDATE`
first and `INSERT` only for the misses. `MERGE` (PostgreSQL 15 and later; in 18 `RETURNING` can name `old` and `new`, observed on PostgreSQL 18.7, 2026-12-08: `MERGE ... RETURNING merge_action(), old.v, new.v` and `INSERT ... ON CONFLICT ... RETURNING old.v, new.v` both ran) is a way to state insert, update and delete branches in one statement, not a speedup; do not choose it for speed.
Risks: `MERGE` has weaker concurrency guarantees than `ON CONFLICT` under simultaneous inserts of the same key (observed on PostgreSQL 18.7, 2026-12-08, with a second session inserting the same key and committing: the `MERGE` failed with `duplicate key value violates unique constraint`, the `INSERT ... ON CONFLICT DO UPDATE` waited and took the conflict path): keep `ON CONFLICT` for contended keys.
Prove: dead tuples and WAL per 1000 rows before and after; `EXPLAIN (ANALYZE, WAL)` shows fewer WAL records for unchanged rows.
Stop: if the same few rows are updated by many sessions, the cost is row-lock contention, not the upsert: redesign the hot row (append events and aggregate; `references/locks-vacuum-bloat.md`).

## Playbook C: bulk backfill or large UPDATE/DELETE

Symptom: one statement touches millions of rows; replicas lag, autovacuum falls behind, locks pile up, the statement runs past `statement_timeout`.
Evidence: row estimate of the target set; `pg_stat_replication` lag; `n_dead_tup` growth; WAL rate from `pg_stat_wal`.
Read: a single transaction holds its locks and its xmin for the whole run, makes dead tuples that cannot be cleaned until it ends, and ships one burst of WAL.
Fix: bounded batches by primary key, one transaction per batch, a plain row lock bounded by `lock_timeout`, a pause that responds to lag.
Do NOT combine `FOR UPDATE SKIP LOCKED` with a keyset high-water mark. Observed on PostgreSQL 18.7, 2026-12-08, with a second session holding row 3: a batch of 5 with
`SKIP LOCKED` returned `max(id) = 6`, so the next batch started above 6 and row 3 stayed unmigrated for good; and a batch whose candidate rows are all locked returns `n = 0`,
which a "stop on zero" loop reads as finished. `SKIP LOCKED` suits a queue where any row may be taken in any order, not a sweep that must visit every row.
```sql
SET lock_timeout = '2s';
BEGIN;
WITH batch AS (
  SELECT id FROM app.events WHERE id > $1 AND NOT migrated ORDER BY id LIMIT 5000 FOR UPDATE
), done AS (
  UPDATE app.events e SET migrated = true FROM batch WHERE e.id = batch.id RETURNING e.id
)
SELECT max(id) AS last_id, count(*) AS n FROM done;
COMMIT;
SELECT EXISTS (SELECT 1 FROM app.events WHERE NOT migrated) AS work_left;
```
Loop in the application or a job: pass `last_id` back as `$1` (start at 0). If a batch fails with `canceling statement due to lock timeout` (observed: the error names the locked tuple),
roll back and retry the SAME batch with the same `$1` after a short backoff, never advancing the mark past a batch that did not commit, but BOUND the retries: at most 3 to 5 attempts per batch,
then stop the job and escalate with the holder, because a session idle in a transaction that holds one row would otherwise stall the loop forever. After the lock timeout the waiter is gone, so find
the holder from the oldest open transactions:
```sql
SELECT pid, usename, state, now() - xact_start AS xact_age, left(query, 80) AS last_query
FROM pg_stat_activity
WHERE xact_start IS NOT NULL AND pid <> pg_backend_pid()
ORDER BY xact_start LIMIT 5;
```
Observed on PostgreSQL 18.7, 2026-12-08, with a second session holding row 3 and 3 attempts allowed: three `lock timeout` attempts, then the escalation query listed that session first. Do not terminate it
without its owner. Commit per batch. Between batches sleep while replica lag (`pg_stat_replication`, `replay_lag`) exceeds the owner's bound, and let autovacuum or a separate `VACUUM (ANALYZE) app.events`
(not inside the batch transaction) keep up. Terminate on the explicit check: when a batch returns `n = 0`, run the `work_left` query; `false` ends the job, `true` means rows remain below the mark
(inserted late or changed back), so restart from `$1 = 0`, but bound the full passes too (say 3): a table that keeps producing unmigrated rows below the mark is a design finding, not a loop to run forever.
The `id > $1` order needs the primary-key index, and a partial index on the not-yet-migrated predicate keeps every rescan and the `work_left` check cheap as the migrated share grows:
```sql
CREATE INDEX CONCURRENTLY events_unmigrated ON app.events (id) WHERE NOT migrated;
```
Keyset beats `OFFSET`; drop the partial index when the job ends.
Fixes ranked: batch the existing statement; for a rewrite of most of the table, build a new table and swap (`references/partitioning.md`, shadow table); `ALTER TABLE ... ADD COLUMN`
with a constant default is metadata-only, a volatile default or a type change rewrites: `references/locks-vacuum-bloat.md`.
Risks: batches are not atomic as a whole: the job must be idempotent and resumable (the `migrated` flag or the high-water `id`); readers see a half-migrated table, so
the application must handle both shapes until the end.
Prove: max replica lag, WAL per minute, lock waits, and the longest transaction age stayed under the owner's stated bounds during the run; row count of remaining work reaches zero.
Stop: hand a table that must be rewritten under load, or a change spanning services, to `prod-architect` (card `online-schema-change`).

## Playbook D: the write path is bounded by index and constraint work

Symptom: insert/update cost grows with the number of indexes; `wal_bytes` per row much larger than the row.
Evidence:
```sql
SELECT relname, n_tup_ins, n_tup_upd, n_tup_hot_upd,
       round(100.0 * n_tup_hot_upd / NULLIF(n_tup_upd, 0), 1) AS hot_pct
FROM pg_stat_user_tables WHERE n_tup_upd > 0 ORDER BY n_tup_upd DESC LIMIT 10;

SELECT indexrelid::regclass AS idx, idx_scan, pg_size_pretty(pg_relation_size(indexrelid)) AS size
FROM pg_stat_user_indexes WHERE relid = 'app.orders'::regclass ORDER BY idx_scan;
```
Read: every index adds a write per row version; an update that changes an indexed column, or finds no room on the page, cannot be HOT and touches every index.
Low `hot_pct` on an update-heavy table with free-able indexes is the finding. An index with `idx_scan = 0` over a full business cycle is pure write cost
(`references/indexing.md`, unused detection; confirm the replica does not use it).
Fixes ranked: drop unused and duplicate indexes (`DROP INDEX CONCURRENTLY`); stop updating an indexed column needlessly (the no-op guard in B); lower `fillfactor`
on update-heavy tables so new versions fit on the same page (`ALTER TABLE t SET (fillfactor = 85);` applies to new pages, so rewrite or let churn fill it; cost: a larger table);
move a rarely-read secondary index to a partial index over the live subset.
Deferred constraints: `DEFERRABLE INITIALLY DEFERRED` foreign keys and unique constraints are checked at commit, which allows reordered batch loads but moves the failure to
the commit and makes a unique constraint use a slower check path; use it for a load ordering problem, not as a default. A trigger fires per row: `EXPLAIN ANALYZE` shows
`Trigger ... time`; replace per-row triggers with a statement-level one using transition tables (`REFERENCING NEW TABLE AS nt`) when the work is set-based.
Foreign keys need an index on the referencing column or every parent delete and update scans the child (`references/indexing.md`).
Prove: `wal_bytes` per row and `hot_pct` before and after; the read queries that used a dropped index still meet their targets (Protocol D in `evidence-loop.md`).
Stop: if the table still cannot absorb the write rate with the indexes the reads need, the shape is wrong: partition by time, or move reporting reads off it (`prod-architect`).

## Playbook E: staging data before it lands

Symptom: loading into a live table is slow or blocks readers; validation failures mid-load waste the work.
Fix: stage, validate, then move in one set-based statement. An `UNLOGGED` staging table skips WAL: faster, but its contents are truncated after a crash and it is not
replicated, so it is only ever a scratch copy of data you can reload.
```sql
CREATE UNLOGGED TABLE app.import_stage (LIKE app.items INCLUDING DEFAULTS);
-- COPY into app.import_stage, then validate in SQL, then:
INSERT INTO app.items SELECT * FROM app.import_stage ON CONFLICT (id) DO NOTHING;
DROP TABLE app.import_stage;
```
Risks: staging a table the application also reads (never); leaving the stage table behind; a stage with indexes defeats the point (index after load, or not at all).
Also after a large load run `ANALYZE` by hand (`references/statistics-and-planner.md`). Prove: load time and WAL volume with and without staging; row counts equal between stage and target.
