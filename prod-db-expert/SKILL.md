---
name: prod-db-expert
description: >
  Diagnose and fix an EXISTING database workload: slow query, plan, index, view or materialized view, analytics
  SQL, locks, bloat, vacuum; also table design (keys, types, constraints, indexes) and migration SQL. Use when
  evidence (plans, statistics) must precede advice. Postgres first; per-engine references. Which store, or moving
  load off the primary: prod-architect; PR review: prod-review.
license: Proprietary. LICENSE at the repository root has complete terms
metadata:
  version: "1.0"
---
## When to use

- Use when: a query is slow or unstable; "should we add an index"; a view, materialized view or report query is designed or slow; a migration's SQL or table design is reviewed for locks, rewrites, access paths; autovacuum, bloat, lock waits; database capacity.
- Routing: "move reports off the primary / to a warehouse", which store or system shape -> prod-architect. A diff or PR review -> prod-review (may call these references). Intent planning -> prod-spec. Table-level design (keys, types, constraints, indexes, partitioning) in an engine listed below -> here.

# prod-db-expert: evidence, diagnosis, cheapest fix, proof

Engines: PostgreSQL 18 (module `db-postgres`, pin 18.7, Timescale 2.32.1 variant) is the default; MongoDB 8.0 (`db-mongo`, 8.0.34) and the engines of `db-mysql`, `db-sqlserver`, `db-sqlite`, `db-clickhouse`, `db-cassandra`, `db-opensearch`, `db-dynamodb` each have a reference below (DynamoDB: also card `key-value-table-key-design`; ask for throttle and hot-partition metrics). Another engine has a module only if a `db-<engine>` directory exists under `prod-new/modules/`; with no module or reference, say so, emit a gap row (step 7), answer only from supplied facts.

Read `references/preamble.md` first, except §1 (its input is the evidence of step 1, not a resolved context) and §4 (its output is the findings block of step 6); §4b still applies.

References: open only the file for the engine or topic at hand; never read them all. PostgreSQL stays the default; an engine file applies only when the task is on that engine.

| File | Load when |
|---|---|
| `references/preamble.md` | always, first (read-first rule above) |
| `references/working-with-owners.md` | only when the preamble orders it |
| `references/plan-reading.md` | an unfamiliar plan node |
| `references/indexing.md` | designing or pruning an index |
| `references/query-rewrites.md` | the cause is query shape |
| `references/statistics-and-planner.md` | wrong estimates, plan flips |
| `references/join-strategies.md` | a join node or join order is the problem |
| `references/views-and-materialisation.md` | any view or summary table |
| `references/analytics.md` | reports, windows, partitions, Timescale |
| `references/view-and-analytics-patterns.md` | deeper window/view/report patterns, after the two above |
| `references/locks-vacuum-bloat.md` | waits, bloat, locking migrations |
| `references/evidence-loop.md` | top statements, plan capture, waits, proof |
| `references/planner-playbooks.md` | plan walk, estimates, indexes, plan flips, rewrites, spills |
| `references/write-path.md` | slow writes, upserts, backfills, staging |
| `references/views-reporting-playbooks.md` | view push-down, updatable views, matview refresh, windows |
| `references/partitioning.md` | partition, prune, attach/detach, migrate |
| `references/connection-pooling.md` | connection counts, pool sizing, pooler, timeouts |
| `references/mongo.md` | every MongoDB task |
| `references/mongo-playbooks.md` | Mongo plans, compound indexes, pipelines, `$lookup` |
| `references/mongo-schema-writes.md` | Mongo document shape, time series, validation, write concern, upsert races |
| `references/mongo-ops.md` | Mongo profiler, `$currentOp`, `$indexStats`, roles, not-run list |
| `references/mysql.md` | MySQL / MariaDB |
| `references/sqlserver.md` | SQL Server / Azure SQL |
| `references/sqlite.md` | SQLite |
| `references/clickhouse.md` | ClickHouse |
| `references/cassandra.md` | Cassandra |
| `references/opensearch.md` | OpenSearch / Elasticsearch |
| `references/dynamodb.md` | DynamoDB |
| `references/replication-lag.md` | replica lag, slots |
| `references/postgres-major-upgrade.md` | major upgrade |
| `references/views-engines-and-fdw.md` | non-Postgres matviews, FDW |

<!-- on-demand: references/view-and-analytics-patterns.md references/evidence-loop.md references/planner-playbooks.md references/write-path.md references/views-reporting-playbooks.md references/mongo-playbooks.md references/mongo-schema-writes.md references/mongo-ops.md references/mysql.md references/sqlserver.md references/sqlite.md references/clickhouse.md references/cassandra.md references/opensearch.md references/dynamodb.md references/replication-lag.md references/postgres-major-upgrade.md references/views-engines-and-fdw.md -->

Cards (`prod-architect/cards/`) linked, not restated: `index-and-access-path-choice`, `query-planner-trust-and-limits`, `analytical-query-execution`, `oltp-vs-analytics-store`, `online-schema-change`, `partitioning-and-rebalancing`.

## Procedure

### 0. Triage: is it running, waiting, or is the system saturated?

NEVER `EXPLAIN ANALYZE` a possibly stuck statement (it queues behind its lock). As `app_monitor` (`pg_monitor`; the only role seeing other sessions' state and text):
```sql
SELECT pid, usename, state, wait_event_type, wait_event, pg_blocking_pids(pid) AS blocked_by,
       now() - query_start AS running, left(query, 100) AS query
FROM pg_stat_activity WHERE pid = <pid>;
SELECT state, wait_event_type, count(*) FROM pg_stat_activity WHERE backend_type = 'client backend' GROUP BY 1, 2 ORDER BY 3 DESC;
```
Lock wait (`blocked_by` non-empty): go to `references/locks-vacuum-bloat.md`, stop. A "stuck" `app_rw` write may show as lock-timeout errors (2 s `lock_timeout`) in the application log, its pid is gone: read the server log's `log_lock_waits` lines (naming the holder): same path. Many sessions waiting on I/O or CPU: say saturated first. Only a running, slow one continues.

### 1. Evidence before advice (non-negotiable)

Never advise from query text alone; collect or ask for each input, else say `cannot conclude: missing <input>`.

| Input | How to get it |
|---|---|
| Query with REAL parameter values | from the application's log or trace, or the asker. The module sets `log_parameter_max_length = 0`, `log_min_error_statement = panic`: the server log (finished, over 250ms) and `pg_stat_activity` carry no values, and a timeout-killed statement is not logged. Never invent: agree representative AND worst-case sets (largest tenant, widest range) with the owner; say which were used |
| Plan | `EXPLAIN (ANALYZE, BUFFERS, SETTINGS) <query>;` (BUFFERS is automatic in PG 18). Add `WAL` for writes, `SERIALIZE` for big results. A write: the writing role in `BEGIN; EXPLAIN (ANALYZE) <stmt>; ROLLBACK;` (it really executes; copy when in doubt). If ANALYZE cannot run: plain `EXPLAIN`, the reason, conclusions estimate-only |
| Definitions, row counts, dead tuples, analyze age | `\d+ schema.table`; `SELECT relname, n_live_tup, n_dead_tup, last_autoanalyze, n_mod_since_analyze FROM pg_stat_user_tables WHERE relname = '<t>';` |
| Column statistics | `SELECT attname, n_distinct, null_frac, correlation, most_common_vals, most_common_freqs FROM pg_stats WHERE tablename = '<t>';` |
| Statement workload | `SELECT calls, total_exec_time, mean_exec_time, rows, shared_blks_read, temp_blks_written FROM public.pg_stat_statements WHERE queryid = <id>;` (qualified: app roles use `search_path=app`; only `app_monitor` sees all roles' rows) |
| Version, settings | `SELECT version();`; `SELECT name, setting, source FROM pg_settings WHERE source NOT IN ('default','override');` |

Roles (`roles.sql`): `app_monitor` sees all sessions and statement text, no table grants, 5 s. `app_ro` reads `app` tables, 30 s, sees only its own session text. `app_rw` DML, 5 s. `app_migrator`/`app_owner` 10 min. So: find the `queryid` as monitor; plan as `app_ro` (reads) or `app_rw` (writes, rolled back). If the query outlives the role's timeout: plain `EXPLAIN`, then ANALYZE on a subset (one partition, a narrower range). Only with the owner's OK, off-peak, never for a write: `SET LOCAL statement_timeout` INSIDE the diagnostic transaction, ceiling ~5 min, reason in the findings; never `ALTER ROLE`. An observation the roles cannot make is a gap row (step 7).

### 2. Read the plan in a fixed order

Details: `references/plan-reading.md`. In order:

1. Estimate vs actual rows: find the FIRST (deepest) node off by more than 10x; the cause sits upstream of the slow node.
2. Exclusive time per node (minus children) times `loops`; inclusive time always points at the root.
3. Buffers `hit` vs `read`: many reads on a cheap-looking node: cold cache or bad access path.
4. Spills: `external merge Disk:`, hash `Batches` above 1.
5. `loops` times per-loop cost.
6. `Rows Removed by Filter` far above rows returned: rows read to be discarded.
7. `Heap Fetches` on an Index Only Scan (stale visibility map); `Workers Launched` below `Planned`; `JIT:` and `Planning Time` against `Execution Time`.

### 3. Diagnose: ONE primary cause class, at most ONE contributing

Each with quoted evidence; the ladder fixes the primary first.

| Class | Confirming evidence |
|---|---|
| Missing or unsuitable index | Seq Scan or wide scan, high `Rows Removed by Filter`, selective predicate, no index led by the equality columns |
| Misestimate | first node 10x off; old `last_autoanalyze`; correlated predicates multiplied |
| Query shape | function or cast on the column, leading `LIKE '%x'`, `OR` across columns, deep `OFFSET`, `SELECT *`, N+1 (many identical calls) |
| Join order or strategy | nested loop over a large outer; hash batching |
| Sort or aggregate memory | `Disk:` on Sort, `Batches` over 1, `temp_blks_written` |
| Lock wait | step 0: non-empty `blocked_by` or `wait_event_type = 'Lock'` |
| Bloat or dead tuples | large `n_dead_tup` share; an old transaction holds the xmin horizon |
| Cold cache or I/O | run-to-run variance; `read` dominates `hit`; `I/O Timings` |
| Plan instability | fast with literals, slow prepared; plan flips after ANALYZE (`references/statistics-and-planner.md`) |

### 4. Fix ladder: cheapest and most reversible first

Stop at the first rung meeting the goal. A rung changing an API or data contract (keyset pagination for OFFSET, a staleness window) is marked CONTRACT CHANGE, keeps the old path until clients move, and comes after an index if that alone meets the target. Each rung: exact SQL, safe application, cost, rollback.

1. Rewrite the query (`references/query-rewrites.md`).
2. Statistics: `ANALYZE`, column target, extended statistics (`references/statistics-and-planner.md`). Rollback: drop, reset.
3. An index per `references/indexing.md` (rollout: `online-schema-change`): `CREATE INDEX CONCURRENTLY` (not in a transaction block; a failure leaves an INVALID index); state write cost, space. Rollback: `DROP INDEX CONCURRENTLY`.
4. Scoped settings (`SET LOCAL work_mem = '64MB'`): memory multiplies by concurrent sort nodes times connections: compute it. Rollback: `RESET`. No module conf edit unless capacity is the finding.
5. Schema change: lock and rewrite risk per `references/locks-vacuum-bloat.md`; partitioning per `partitioning-and-rebalancing`.
6. Materialisation (`references/views-and-materialisation.md`): a staleness contract plus refresh load. Order versus moving off the primary: `analytical-query-execution`, then `oltp-vs-analytics-store`.
7. Other store or replica: prod-architect; no replica/pooler (gap; lag alert idle).

### 5. Prove it

- Re-run the same EXPLAIN and parameters on comparable data; compare step 2 numbers; median of 3; after an index check the plan shape (no ordered scan is guaranteed).
- Check the table's other top queries (`total_exec_time`) did not regress.
- State what was NOT measured (production volume, skew, concurrency, write rate). A tiny dataset proves shape only.

### 6. Output: a findings block

As prod-review: BLOCKER (data loss, unbounded hot-table lock, outage-sized rewrite), WARNING (degrades at scale), MISSING TESTS (no explain gate guards the path), NOT VALIDATED.

```
[WARNING] <title>   file:line or object name
cause class : <primary>; contributing: <one, or none>
evidence    : <quoted plan lines, pg_stats rows, with numbers; parameters used>
change      : <exact SQL/DDL>, applied how: <online method>; CONTRACT CHANGE if so
before/after: <total time, buffers, rows examined; same parameters>
cost / risk : <write amplification, space, lock level; other queries checked>
rollback    : <exact SQL>
not validated: <production volume, concurrency, ...>
```

End with "Not validated".

### 7. Gap reporting

When the module lacks what the task needs (an extension, a role grant, a capability), emit a paste-ready row of
`prod-architect/cards/coverage-ledger.tsv` (read its header): `module<TAB><module>: <capability><TAB>owner<TAB>reason<TAB>expiry`, expiry within 90 days; kinds are `module` and `source` only. Real owner; never edit it.
A missing decision card is no ledger row: write a plain line `card missing: <topic>` (as prod-architect does) plus why in the findings.
Typical gaps: no pooler/replica; no `auto_explain`, `pgstattuple`, `pg_trgm`, `hypopg`; no other-engine module; default memory settings; no role that reads data and sees all statement text; no `pg_signal_backend` grant to anyone. Check the tree first.
