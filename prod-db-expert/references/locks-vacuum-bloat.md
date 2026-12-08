<!-- sql-parse -->
# Locks, vacuum and bloat (PostgreSQL)

Cards: `online-schema-change`, `isolation-level-choice`. The module logs lock waits, temp files over 10 MB, autovacuum runs over 1 s.

## Locks that matter

- Row-level: `UPDATE`, `DELETE`, `SELECT ... FOR UPDATE` lock the rows touched; a waiter queues behind the holder. `SKIP LOCKED` and `NOWAIT` change that (card `queue-in-the-database`).
- `ACCESS EXCLUSIVE`: most `ALTER TABLE` forms, `DROP`, `TRUNCATE`, `VACUUM FULL`; non-concurrent `REFRESH MATERIALIZED VIEW` may block readers. Plain `REINDEX` locks out writes and takes ACCESS EXCLUSIVE on the index; since the planner takes a lock on every index of the table, it blocks almost any query on it (except cached prepared plans not using that index): an outage on a hot table, so use `REINDEX CONCURRENTLY` (not in a transaction block).
- `SHARE`: plain `CREATE INDEX`; blocks writes for the whole build. `SHARE UPDATE EXCLUSIVE`: `CREATE INDEX CONCURRENTLY`, `VALIDATE CONSTRAINT`, vacuum, analyze.
- Lock queue effect: DDL that needs ACCESS EXCLUSIVE waits behind one long reader, and then every NEW query on the table queues behind the DDL. Run DDL with a short `lock_timeout` (`app_migrator`: 5 s) and retry; never wait unbounded.
- Safe-by-shape DDL: `ADD COLUMN` with a constant or no default is metadata only; `ADD CONSTRAINT ... NOT VALID` then `VALIDATE CONSTRAINT` (lighter lock), foreign keys the same way; `SET NOT NULL` scans the table unless a validated `CHECK (col IS NOT NULL)` exists first (PostgreSQL 18 also allows `NOT NULL ... NOT VALID`); a type change usually rewrites the table: add column, backfill in batches, swap.
- 
## Finding who blocks whom

Run as `app_monitor`. Walk to the ROOT of the chain (the session that waits for nobody) from the stuck pid:
```sql
WITH RECURSIVE chain(pid, depth) AS (
  SELECT <stuck_pid>, 0
  UNION ALL
  SELECT b, c.depth + 1 FROM chain c, unnest(pg_blocking_pids(c.pid)) AS b WHERE c.depth < 10
)
SELECT DISTINCT a.pid, a.usename, a.state, a.xact_start, left(a.query, 120) AS last_query
FROM chain c JOIN pg_stat_activity a ON a.pid = c.pid
WHERE c.depth > 0 AND cardinality(pg_blocking_pids(c.pid)) = 0;
```
Empty result: chain deeper than the cap, a cycle (a deadlock, broken after `deadlock_timeout`), or the pid is no longer blocked: re-run step 0. An `app_rw` write gives up after 2 s, so its pid is usually gone: read the `log_lock_waits` lines in the server log, which name the holding pid, or list sessions with an old `xact_start`. A root `idle in transaction` is an application that left a transaction open (`query` is its last statement).
Acting, in this order: (1) ask the owner of the root session; (2) `pg_cancel_backend(pid)` ends a running statement but does nothing to an `idle in transaction` session; (3) `pg_terminate_backend(pid)` last: ends the session, rolls back its work.
Module fact: `roles.sql` grants `pg_signal_backend` to no role and `app_monitor` cannot signal other roles' sessions, so only a superuser or the session's own role can act: record a gap row.
Timeouts (statement / lock / idle-in-transaction): `app_rw` 5s / 2s / 10s, `app_ro` 30s / 2s / 30s, `app_migrator` 10min / 5s / 5min. A blocked `app_rw` write shows as repeated lock-timeout errors, not a long wait. A firing timeout is a defect to fix.

## Vacuum and autovacuum

Vacuum makes dead row versions' space reusable (no file shrink), refreshes the visibility map, freezes old xids.
```sql
SELECT relname, n_live_tup, n_dead_tup, round(100.0 * n_dead_tup / nullif(n_live_tup + n_dead_tup, 0), 1) AS dead_pct,
       last_autovacuum, last_autoanalyze
FROM pg_stat_user_tables ORDER BY n_dead_tup DESC LIMIT 20;
```
- Trigger: `autovacuum_vacuum_threshold + autovacuum_vacuum_scale_factor * reltuples` (default factor 20 percent): on 100 million rows that is 20 million dead rows. Per table: `ALTER TABLE t SET (autovacuum_vacuum_scale_factor = 0.01, autovacuum_vacuum_threshold = 1000, autovacuum_analyze_scale_factor = 0.02);` (rollback: `RESET (...)`). PostgreSQL 18 adds `autovacuum_vacuum_max_threshold`, a cap on the dead-tuple count that triggers it.
- Runs that never catch up (`pg_stat_progress_vacuum`): review `autovacuum_vacuum_cost_limit` and `autovacuum_max_workers` (global: report, do not edit the module conf).
- Vacuum cannot remove versions still visible to the oldest open transaction. Find the holder: `SELECT pid, state, backend_xmin, now() - xact_start AS age FROM pg_stat_activity WHERE backend_xmin IS NOT NULL ORDER BY age(backend_xmin) DESC LIMIT 5;` Also check `SELECT slot_name, active, xmin, catalog_xmin, restart_lsn FROM pg_replication_slots;` (`xmin`, `catalog_xmin` hold back cleanup; `restart_lsn` retains WAL) and `pg_prepared_xacts`.

## Bloat

Dead space in table or index files. Cheap signals: dead percent above roughly 20 and growing; file size (`pg_table_size`, `pg_indexes_size`) far above rows times width.
An exact measure needs `pgstattuple`, which the module bootstrap does not create (availability in the alpine image unverified): report a gap.
Remedies, least invasive first: end the horizon holder; tune that table's autovacuum; `REINDEX INDEX CONCURRENTLY` for index bloat; copy-and-swap (no repack tool in the module); `VACUUM FULL` is an outage on a hot table.

## HOT updates and fillfactor

A heap-only-tuple update skips the indexes when no indexed column changes and the page has room. `SELECT relname, n_tup_upd, n_tup_hot_upd FROM pg_stat_user_tables WHERE relname = '<t>';` A low share means indexed columns change or pages are full.
`ALTER TABLE t SET (fillfactor = 85);` leaves room in new pages (existing pages change only after a rewrite).

## Wraparound

Transaction ids wrap and must be frozen. Monitor: `SELECT datname, age(datfrozenxid) FROM pg_database ORDER BY 2 DESC;` and `SELECT relname, age(relfrozenxid) FROM pg_class WHERE relkind = 'r' ORDER BY 2 DESC LIMIT 10;`.
Autovacuum forces a freeze at `autovacuum_freeze_max_age` (default 200 million); the hard limit is about 2.1 billion, so past about a billion is urgent. Fix: free the horizon, then `VACUUM (FREEZE, VERBOSE) t;` on the oldest tables.
