<!-- sql-parse -->
# Declarative partitioning (PostgreSQL 14 to 18)

Cards: `partitioning-and-rebalancing` (partition vs shard, rebalancing), `online-schema-change`. This file is the single-node mechanics. Partitioning is a
maintenance and pruning tool, not a speed switch: it helps only when the predicate carries the partition key or when data leaves by whole partitions.
Chunked time-series is in `analytics.md` (Timescale section); here only what differs. Behaviour that needs a given version says so; anything else holds for 14 to 18.

## When it helps, when it does not

- Helps: (1) retention by dropping or detaching a period (no `DELETE`, no bloat, no vacuum debt); (2) most queries carry the key and touch a small share of the data, so pruning removes
  the rest; (3) per-partition maintenance (vacuum, reindex, move cold partitions to another tablespace) on a table too big to maintain whole; (4) bulk loads attached as a finished table.
- Does NOT help: a query without the key in its predicate (it scans every partition, with one index descent per partition: slower than the unpartitioned table); a table that fits in
  cache and is already fast; a point lookup by a non-key column (N index probes instead of one); an unindexed table (partitioning is not an index substitute: inside the pruned set you still need an index or a scan).
- Evidence before proposing it: the top queries from `pg_stat_statements` and the WHERE clause of each (share that has the key); table size and growth (`pg_total_relation_size`); the retention rule;
  what hurts now (vacuum duration, index size beyond cache, `DELETE` batches). No named pain: do not partition (an index or a rewrite is cheaper and reversible; partitioning is not).

## Strategy and key

- Range: time or monotonically growing id; retention maps to partitions; the default for event, ledger and log tables. List: a small closed set (region, tenant tier); a new value needs a new partition.
  Hash (`MODULUS m, REMAINDER r`): spreads write and size evenly when there is no range; prunes only on equality (`key = $1`), never on a range; changing `m` means rebuilding.
- Choose the key from the predicate that appears in nearly every query AND in the retention rule. Both rarely coincide for a table also queried by tenant: then partition by time and index
  `(tenant_id, ts)` per partition, or by tenant hash and give up time retention by drop. State the trade in the finding.
- Granularity from retention and query shape: a partition should be the unit you drop or scan. Retention 90 days with day partitions gives 90 children; with week partitions 13. Query ranges that span
  many partitions pay one descent per partition, so granularity finer than the typical range multiplies index probes. Starting point: keep total partitions in the tens to low hundreds;
  thousands need proof (below). Size per partition: big enough that its index and vacuum overhead is amortised (often hundreds of MB to a few GB), small enough to rebuild in the maintenance window.
- Partition count costs, measure both: planning time (`Planning Time:` in `EXPLAIN ANALYZE` of a pruned and an unpruned query; it grows with the number of partitions the planner must consider,
  and pruning large counts got much cheaper in PG 12 and again in later releases, so older numbers from blogs mislead: measure on the target version) and lock footprint (a statement that cannot prune
  locks every partition and each of its indexes: `max_locks_per_transaction` (default 64) sizes the shared lock table, and the per-backend fast-path lock slots (16 up to PG 17; PG 18 scales them with
  that setting, verify in the release notes) run out, which moves lock traffic to the shared table; symptom `wait_event = LockManager` in `pg_stat_activity` under concurrency).
  Plan a worst case: partitions x (1 + indexes per partition) locks per unpruned statement.

## Pruning: see it in the plan

- Plan-time pruning (constants and immutable expressions): the pruned children simply do not appear under the `Append`/`Merge Append`. Count children against `pg_partition_tree`.
- Initial (executor start) pruning (PG 11+; parameters of a prepared statement or stable functions such as `now()`): all children are planned, then removed at start; the plan shows `Subplans Removed: N`
  under the Append. A generic plan after five custom ones is why a prepared query suddenly shows many children (see `statistics-and-planner.md`, plan instability).
- Run-time pruning (PG 11+; values from an outer nested-loop row or a subquery): children stay in the plan; with `EXPLAIN ANALYZE` the ones skipped show `(never executed)`, and the executed ones show `loops`.
- No pruning at all: every child appears and runs. Typical causes, each checkable in the plan: no key predicate; the key wrapped in a function or cast (`date_trunc('day', ts) = ...`, `ts::date`); `OR` mixing key
  and non-key conditions; a parameter of a different type forcing a cast on the key; a join on the key where neither side is constant and run-time pruning is not possible (hash join builds from the other side first).
  `enable_partition_pruning` is on by default; `SHOW enable_partition_pruning;` rules out a session override. Fix: rewrite the predicate as a sargable range on the raw key (`ts >= $1 AND ts < $1 + interval '1 day'`).
- Verify a fix: same `EXPLAIN (ANALYZE, BUFFERS)`, children listed or executed before and after, `Buffers` and `Planning Time` both compared.

## Partition-wise join and aggregate

- `enable_partitionwise_join` and `enable_partitionwise_aggregate` are off by default (PG 11+) because they raise planning time and memory. They need both sides partitioned on the join key with matching
  bounds (PG 13 accepts differing but compatible bounds), an equi-join on the key, and for the aggregate a GROUP BY that contains the key (otherwise only a partial aggregate per child, then a finalize step).
- Evidence for turning on: a join of two large partitioned tables on the key whose plan shows one big hash or merge join with a spill (`Batches` above 1, `Disk:`), where per-partition joins would fit work_mem.
  Test with `SET LOCAL enable_partitionwise_join = on` inside a transaction, compare the plan (one join node per child under an Append) and `Planning Time`; keep it on per role or per transaction, not globally, unless
  planning time of the rest of the workload was measured. Parallel append can also scan children concurrently without these settings.

## Indexes, uniqueness, foreign keys

- An index on the parent is a template: each child gets its own physical index. A unique or primary key constraint MUST include every partition key column (the engine cannot enforce uniqueness across children otherwise):
  `PRIMARY KEY (id, created_at)`. So `id` alone is not unique across the table by constraint; if a caller needs that guarantee, it needs a separate lookup table or a globally unique generator.
- `CREATE INDEX CONCURRENTLY` is not supported on the parent. Recipe: `CREATE INDEX name ON ONLY parent (...)` (instant, leaves the index invalid), `CREATE INDEX CONCURRENTLY child_idx ON child (...)` for each child,
  `ALTER INDEX name ATTACH PARTITION child_idx`; the parent index turns valid when every child is attached (`SELECT indexrelid::regclass, indisvalid FROM pg_index WHERE indrelid = 'parent'::regclass;`).
- Foreign keys: from a partitioned table to another table works since PG 11; referencing a partitioned table needs PG 12 and a unique constraint that includes the key, which makes the referencing row carry the key too.
  Evidence of the cost: a `DELETE` on the referenced table probes the referencing partitioned table in every child (one probe per partition in `EXPLAIN ANALYZE` of the delete, FK trigger time), so the FK columns need an index on each child.
- `ON CONFLICT` needs a unique index as arbiter, so its target must include the partition key.

## Attach, detach, default partition: locks

| Operation | Lock | Notes |
|---|---|---|
| `CREATE TABLE ... PARTITION OF` | `ACCESS EXCLUSIVE` on the parent (PG 14 to 18: blocks reads and writes; the reason to prefer a standalone table plus `ATTACH`), and on the new child | with a DEFAULT partition it scans the default for rows that now belong to the new one |
| `ATTACH PARTITION` | `SHARE UPDATE EXCLUSIVE` on parent (PG 12+), `ACCESS EXCLUSIVE` on the attached table | scans it to validate the bound unless a validated `CHECK` that implies the bound exists; with a DEFAULT partition it also locks the default (reportedly `ACCESS EXCLUSIVE`: verify) and scans it, unless a `CHECK` on the default excludes the new bound |
| `DETACH PARTITION` | `ACCESS EXCLUSIVE` on parent and child | short, but queues every query behind it: run with `lock_timeout` |
| `DETACH PARTITION ... CONCURRENTLY` (PG 14+) | `SHARE UPDATE EXCLUSIVE` on parent, two transactions | not inside a transaction block; refused when the parent has a default partition; an interrupted run leaves a "detach pending" child, finish with `DETACH PARTITION ... FINALIZE` |
| `DROP TABLE child` | `ACCESS EXCLUSIVE` on the child and on the parent | detach concurrently first, then drop the detached table |

- Online attach: build the table, load it, add `CHECK (key IS NOT NULL AND key >= lo AND key < hi) NOT VALID` (the CHECK must imply NOT NULL, or the key column be `NOT NULL`, else ATTACH still scans under the strong lock), then `VALIDATE CONSTRAINT` (weak lock), create its indexes matching the parent's, and only then `ATTACH`: no scan under the strong lock. Drop the redundant CHECK afterwards.
- Default partition hazard: rows with no home land there silently (no error), it grows, every later `ATTACH`/`CREATE ... PARTITION OF` must scan it under a strong lock, and it blocks `DETACH CONCURRENTLY`. Evidence: `SELECT count(*) FROM parent_default;` and its size in the sizes query below.
  Prefer no default plus a job that creates future partitions ahead of time (an insert outside every bound then fails loudly, which is the signal wanted); if one exists, alert on its row count and drain it.
- Create next period's partitions ahead (days or weeks); a missing partition at midnight is an outage of writes.

## Migrating a live unpartitioned table

Pick by size and write rate; every recipe needs a rehearsal on a copy and the owner's agreement. All end with a swap that needs `ACCESS EXCLUSIVE` for a moment (`lock_timeout` 5 s and retry, as `locks-vacuum-bloat.md`).
1. Shadow table and backfill: create the partitioned table, copy in key-ordered batches (`INSERT ... SELECT` limited by key range), keep it current with a trigger or dual write, verify counts and checksums per range, swap by renaming in one transaction.
   Cost: double storage, write amplification during the copy, a window of trigger overhead. Safest to roll back (rename back).
2. Attach the old table as a partition: create the partitioned table with the same columns, give the old table a validated `CHECK` for its whole range, rename old and new, `ATTACH` the old one as the first (large) partition, add new partitions for new data.
   Cost: no copy, minutes of lock; but the old table keeps its bloat, its unique index must already contain the key (otherwise a new unique index over the whole table is a long build), and the first partition is huge until it ages out.
3. Logical replication or a tool such as `pg_partman` (extension, not in the module: record a gap) for automation of partition creation and retention; the migration itself still follows 1 or 2.
- Verify: row counts equal per range before the swap; `EXPLAIN` of the top queries shows pruning; `pg_stat_statements` mean times for the same queryids before and after; replication lag during the copy.

## Retention: drop versus DELETE

- `DELETE` of N rows: N dead tuples, WAL for each, index entries to clean, vacuum work and bloat, lock contention with readers of those rows. A day of 100 million rows deleted by `DELETE` is hours and a vacuum storm; the detach waits for transactions that use the parent (non-blocking for others, but not instant); `DETACH CONCURRENTLY` + `DROP TABLE` is metadata work that does not rewrite or vacuum anything and returns the space to the OS.
- Evidence to choose: `n_dead_tup` growth and vacuum runtime (`pg_stat_user_tables`, `log_autovacuum_min_duration` lines) on the table now. Verify after: size per partition, no dead tuples left behind, no long lock wait in the log.
- Archive before drop if required: detach, `pg_dump` or copy the detached table, then drop.

## Statistics, autovacuum, replication

- Autovacuum and autoanalyze work on the children; the partitioned parent is never autoanalyzed, so its statistics (used for some join and aggregate estimates over the whole tree) are missing or stale: `ANALYZE parent;` on a schedule (see `statistics-and-planner.md`); it also re-analyzes every child, which is expensive on a large tree (PG 18 adds `ANALYZE ONLY parent`: verify). Per-child freshness: `SELECT relname, last_autoanalyze, n_mod_since_analyze FROM pg_stat_user_tables WHERE relname LIKE 'parent\_%';`.
- A child that receives all new rows needs frequent analyze and vacuum: tune that child (`ALTER TABLE child SET (autovacuum_vacuum_scale_factor = ...)`) rather than the parent; old children are frozen and cheap. An all-visible, frozen old partition makes index-only scans effective.
- Logical replication: publishing a partitioned table needs PG 13+; `publish_via_partition_root` decides whether changes arrive under the parent's name or each child's, and a subscriber may have a different partitioning (PG 13+). With `publish_via_partition_root = false`, partitions attached later need `ALTER SUBSCRIPTION ... REFRESH PUBLICATION` on the subscriber. Check what is published with `pg_publication_tables`. Schema (the partitions themselves) is not replicated: create partitions on the subscriber too.

## TimescaleDB hypertables (the managed variant)

Same pruning idea with automatic chunk creation by time (and optional space) and its own chunk exclusion: plans show `ChunkAppend` or a reduced child list. What changes: chunks are created for you; unique indexes must contain the time column; compression and
continuous aggregates exist; retention and compression run as policies; chunk interval sizing rule and the module variant are in `analytics.md`. Do not give Timescale advice the plan cannot confirm: compare chunk count scanned and `Buffers`; version-specific function names: check the installed extension's documentation (`SELECT extversion FROM pg_extension WHERE extname = 'timescaledb';`).

## Diagnostics

```sql
-- the tree, with levels and leaves
SELECT relid::regclass, parentrelid::regclass, isleaf, level FROM pg_partition_tree('app.events');
-- size and rows (estimate) per leaf
SELECT t.relid::regclass AS part, pg_size_pretty(pg_total_relation_size(t.relid)) AS total, c.reltuples::bigint AS est_rows
FROM pg_partition_tree('app.events') t JOIN pg_class c ON c.oid = t.relid WHERE t.isleaf ORDER BY pg_total_relation_size(t.relid) DESC;
-- bound expression of each child and the default
SELECT inhrelid::regclass, pg_get_expr(c.relpartbound, c.oid) FROM pg_inherits i JOIN pg_class c ON c.oid = i.inhrelid WHERE inhparent = 'app.events'::regclass;
-- partition key definition
SELECT pg_get_partkeydef('app.events'::regclass);
```
Skew: one child several times larger than its peers means a bad key or a hot period. A parent that appears as `relkind = 'p'` has no data of its own (`SELECT ... FROM ONLY parent` returns nothing).

## Anti-patterns and the evidence that reveals each

| Anti-pattern | Evidence |
|---|---|
| Partitioned "for performance" with no key in the main queries | plan lists every child; `Planning Time` up, `Buffers` up versus the unpartitioned table |
| Thousands of tiny partitions | `Planning Time` over tens of ms on a pruned query; `LockManager` waits; many files per table |
| Hash by tenant, then range queries by time | no pruning on `ts` predicates; every child scanned |
| Function or cast on the key | children present, no `Subplans Removed` |
| Default partition left to fill | non-trivial `count(*)` in the default; slow attach |
| Parent never analyzed | `last_analyze` null on the parent; bad join estimates over the tree |
| Retention by `DELETE` | dead tuples, long vacuum, table size not shrinking |
| Unique expected on a column without the key | constraint creation error naming the key; duplicates across children |
| Partitions not created ahead | insert errors "no partition of relation found for row" |

Not covered: sharding across nodes (card `partitioning-and-rebalancing`, prod-architect).
