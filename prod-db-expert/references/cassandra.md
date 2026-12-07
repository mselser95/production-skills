# Apache Cassandra (secondary engine)

Same procedure as `SKILL.md`: evidence, one primary cause, cheapest fix, proof. Do not transplant PostgreSQL advice: there is no planner choosing among access paths, no join, no ad hoc filter. The table IS the access path, so most "slow query" findings are a design finding. Targets Cassandra 4.x and 5.x; ScyllaDB is named only where advice changes. Defaults move between releases: where this file says "verify", read the value from the running node (`system_views.settings` in 4.x/5.x, or `DESCRIBE`/`nodetool` output) before quoting it.

## What the module ships (db-cassandra)

Apache Cassandra 5.0.8 (pin in `cassandra/image.lock`), ONE node for dev and CI: TLS required, password auth, roles `app_migrator`, `app_rw`, `app_ro`, `monitor`, `backup`; keyspace `app`, ledger keyspace `app_ledger`. Guardrails in `conf/cassandra.yaml` (read back by `conf/settings.table`): `allow_filtering_enabled`, `materialized_views_enabled`, `sasi_indexes_enabled` and `user_defined_functions_enabled` all `false`; tombstone warn 1000 / fail 10000 (the stock failure threshold is higher: verify); partition size warn 50 MiB / fail 100 MiB; batch size warn 5 KiB / fail 50 KiB (the generic batch thresholds are the only batch settings the module sets); `secondary_indexes_per_table_fail_threshold` 2; IN and cartesian-product limits. Guardrails do not bind superusers; the tombstone and batch thresholds are plain settings, not guardrails, and DO apply to superusers. The switches `allow_filtering_enabled`, `materialized_views_enabled`, `sasi_indexes_enabled` and the UDF flags are guardrail or config flags (the MV key was `enable_materialized_views` in 4.0: verify the name per version). A static gate (`gates/query_check.py`) reads `queries/*.cql` and refuses a partition key not fully bound, ALLOW FILTERING, an unbounded IN, a missing or large LIMIT, an index condition on a high-cardinality column, and any consistency other than LOCAL_QUORUM or QUORUM; the live lane runs every hot query under `TRACING ON` (`bootstrap/trace-queries.sh`) and requires a single-partition read. Tables must state a compaction class, a comment and a bounded TTL (or a `-- ttl-reviewed:` line); the shipped tables use TWCS (1-day windows, 30-day TTL) for time series and size-tiered for the rest. Alert rules (`observability/alerts/cassandra.rules.yml`): `CassandraTombstonesScanned` (p99 above 1000 for 10 min), `CassandraLargePartition` (above 50 MiB), `CassandraPendingCompactions` (above 100 for 15 min), `CassandraDroppedMutations`, `CassandraHintsBacklog`, `CassandraReadRepairHigh`, `CassandraRequestTimeouts`, `CassandraGcPausesHigh`. Known limits: one node means no replication, no repair, no real consistency trade-off, and a trace proves the plan for the seeded data only. Multi-node topology, repair scheduling and consistency tuning are therefore a gap row (step 7), never a settled answer.

## The model: design the table for the query

A table answers the queries it was built for. A query MAY: bind the WHOLE partition key with equality (or `IN` over a few keys, each a separate partition read), then restrict clustering columns in declared order (equality on the leading ones, a range on at most one, the one after the last equality), and read rows in clustering order or its exact reverse. It MAY NOT: skip a partition key column, filter a regular column without an index, sort by anything but the clustering order, join, or aggregate across partitions cheaply. `ALLOW FILTERING` makes the server read candidate rows and discard them: the cost is data scanned, not data returned, and grows with table size.

Design steps: list the queries with their predicates and sort; one table per query shape; partition key = the equality columns that every query binds, chosen so a partition stays bounded; clustering columns = the sort and range columns; write the same fact to each table that needs it. Changing a primary key means a NEW table, a backfill and a cutover: it is never an `ALTER`. Source: Cassandra documentation, "Data modeling".

## Evidence (collect before advising)

| Input | How to get it |
|---|---|
| The statement as the driver sends it | the query text with real key values, its consistency level, its page size, whether it is prepared and idempotent. Without it: `cannot conclude: missing statement` |
| Server-side trace | `cqlsh`: `CONSISTENCY LOCAL_QUORUM; TRACING ON;` then the query. Rows land in `system_traces.sessions/events` (short TTL). Read: replicas contacted, `Merged data from memtables and N sstables`, `Read N live rows and M tombstone cells`, elapsed per step. For a live problem sample instead: `nodetool settraceprobability 0.001` (low; tracing costs writes), reset to 0 afterwards |
| Partition shape | `nodetool tablestats ks.table` (SSTable count, compacted partition max/mean bytes, average and maximum tombstones per slice, local read/write latency); `nodetool tablehistograms ks table` (percentiles for partition size, cell count, SSTables per read, read and write latency). Read p99 and max, not the mean: one wide partition hides in the mean |
| Coordinator view | `nodetool proxyhistograms` (client-visible read, write, range latency per node). Coordinator much slower than `tablehistograms` local latency: network, consistency level, a slow replica, or the driver |
| Hot keys | `nodetool toppartitions ks table <duration_ms>` (sampled reads, writes, size) on the suspect node |
| Node pressure | `nodetool tpstats` (pending, blocked, dropped by stage), `nodetool compactionstats` (pending tasks), `nodetool gcstats`, `nodetool status` (load, ownership skew, down nodes) |
| Slow operations | the server's slow-query logging (`slow_query_log_timeout_in_ms` up to 4.0, `slow_query_log_timeout` in 4.1+: verify; logged at DEBUG to `debug.log`; it times LOCAL reads on the replica, not the client's latency); a tombstone warning line names the query and the count |
| Virtual tables (4.x, 5.x) | `system_views.settings` (live config), `system_views.thread_pools`, `system_views.clients` and `system_views.queries` (running statements), `system_views.sstable_tasks`; 4.1+ also exposes per-table metrics as virtual tables. List what this version has: `DESCRIBE KEYSPACE system_views` |
| Schema | `DESCRIBE TABLE ks.t` (keys, clustering order, compaction, `gc_grace_seconds`, TTL, indexes) |

Percentile windows differ per histogram and reset on restart: say how long the node had been up and under what load. A single node's numbers describe that replica only; compare nodes.

## Diagnose: ONE primary cause class, at most ONE contributing

| Class | Confirming evidence |
|---|---|
| Query not served by the key | trace shows range slice or scatter-gather; `ALLOW FILTERING`; index on a non-key column queried without the partition key; `IN` over many keys |
| Wide or unbounded partition | `tablehistograms` partition size p99 or max approaching the module's 50 MiB warn line (fail at 100 MiB), or a cell count in the order of 100k (rule of thumb: verify against the table's read latency); read latency rising with partition age |
| Tombstones | trace "M tombstone cells" large against live rows; tombstone warn lines; `tablestats` maximum tombstones per slice high |
| Hot partition | `toppartitions` dominated by one key; one replica set at high CPU or dropped messages while others idle |
| Read-before-write, LWT contention | write latency far above plain write; trace shows Paxos phases; timeouts of write type CAS |
| Too many SSTables per read | `tablehistograms` SSTables per read p99 above roughly 5-10 (rule of thumb); pending compactions; wrong compaction strategy |
| Consistency or topology | coordinator latency much above local latency; cross-datacenter quorum; a down replica; dropped mutations or read-repair rate rising |
| Driver side | no server-side slowness in trace or `tablehistograms`, but client latency high: see below |

### Wide and unbounded partitions

A partition grows with every row that shares its key: a "device events" table keyed only by `device_id` never stops growing. Cost shows up as large reads (the whole partition is indexed and compacted as a unit), slow repair and streaming, and GC pressure. Bound it by adding a time or hash bucket to the partition key.

Numbers to size a bucket (do the arithmetic with the real row width from `tablehistograms`): rows per bucket = writes per second per key x bucket seconds; bytes = rows x average row bytes. One write per second at about 100 bytes a row is 86,400 rows and under 10 MB a day: a day bucket is fine. 100 writes per second is 8.6 million rows (about 860 MB) a day: use an hour bucket (360,000 rows, about 36 MB), or an hour bucket plus a hash shard. Keep the largest partition well below the 50 MiB warn line. The reader then queries the buckets it needs (a time range = a handful of single-partition reads, issued concurrently by the application), so the bucket must be computable from the query. Cost: the application owns bucket math, and a range across many buckets is many reads. Rollout: new table with the new key, dual write, backfill, switch reads, drop the old table (the sequencing idea is in the `online-schema-change` card).

### Tombstones

A delete does not remove data: it writes a marker that must outlive `gc_grace_seconds` (which also bounds how long hints are kept, so lowering it can cut hint delivery: verify; and see Repair for the node-down rule) (default 864000, ten days: verify) so every replica learns of it. Reads must merge and skip the markers. Sources: `DELETE` of a row, a cell or a range; a TTL (an expired cell becomes a tombstone that is purgeable only after `gc_grace_seconds` past expiry); writing `null` explicitly (a bound null in a prepared statement writes a tombstone: leave the column unset instead, protocol v4+); overwriting a non-frozen collection (it deletes the old contents first); some list operations; queue patterns (insert, process, delete) in one partition. A read that scans N tombstones pays for N even if it returns one row. Thresholds: `tombstone_warn_threshold` logs, `tombstone_failure_threshold` aborts the read (the module: 1000 and 10000; the stock failure value differs: verify), counted per query, not per partition.

Fixes in order: stop creating them (unset instead of null; frozen collection or per-element writes; do not delete in a hot partition); put expiring data in time-bucketed partitions on TWCS (expired cells still become tombstones; the gain is that a fully expired SSTable is dropped whole); shorten reads with a clustering bound so the scan skips the deleted span; only then lower `gc_grace_seconds`, which is safe only if repair completes within the new value on every node (see Repair). Verify with the trace line and `tablestats` tombstones per slice before and after, over comparable data.

### Read-before-write and lightweight transactions

`INSERT/UPDATE ... IF`, `IF NOT EXISTS` and `IF EXISTS` run a Paxos round per partition: several round trips between the replicas of that partition (the classic variant is four; 4.1+ offers a cheaper Paxos v2 selected by `paxos_variant`; adopting it needs every node on 4.1+, Paxos repair running and `paxos_state_purging: repaired`, and is effectively not reversible; whether 5.0's stock yaml defaults to v2: verify), serialised per partition. Use them for rare claims (a unique username), never on a hot key or in a loop. Contention (many writers on one key) shows as CAS write timeouts and a rising proxy write latency. Serial consistency (`SERIAL` or `LOCAL_SERIAL`) is set separately from the commit consistency of the statement. A CAS write timeout has an UNKNOWN outcome: read the row at SERIAL before retrying. Any write that timed out is NOT rolled back and may still land, so retries must be idempotent. Never mix LWT and plain writes on the same cells: the plain write bypasses the protocol. Other read-before-write shapes: list element set/remove by index, the replica-side read a counter increment performs, and the application pattern `SELECT` then `UPDATE` (a race with no isolation). Replace with an idempotent upsert keyed so concurrent writes converge, a single writer per key, or an event row appended and folded on read.

### Secondary indexes, SAI, materialized views, a second table

- Legacy secondary index: local to each node, so a query without the partition key contacts many nodes. Works for a low-to-medium cardinality column queried WITH the partition key; bad on very high or very low cardinality, and on frequently updated or deleted columns. The module sets an index-count guardrail per table and its gate refuses an index on a high-cardinality column.
- SAI (storage-attached index, Cassandra 5.0): a newer local index with equality and range support and less write overhead; still a per-node structure, so the scatter cost without the partition key remains. Treat it as the better index, not as permission to skip the key. Verify the syntax and limits against the 5.0 release notes.
- Materialized views: a server-maintained second table. They were marked experimental in 3.0.16/3.11.2 and are disabled by default since 4.0 (config key `enable_materialized_views` in 4.0, `materialized_views_enabled` in 4.1+); they carry known consistency and repair problems, and the module sets the flag `false`. Do not recommend one for production without the owner's explicit decision.
- The default answer for a second access path: a second table written by the application in the same logged batch (a logged batch across partitions is eventually applied in full with NO isolation between partitions; see Batches) or by an idempotent writer, with a reconcile job counting rows between the two.

### Batches

A logged batch gives atomicity across partitions (all writes eventually applied) through a batch log on other nodes: it costs coordinator and replica work and is NOT isolated and NOT a performance feature. An unlogged batch to a SINGLE partition is a legitimate bulk write (one mutation); an unlogged batch across partitions makes one coordinator fan out and is slower than individual asynchronous writes. Size is limited (the module warns at 5 KiB, fails at 50 KiB). Evidence: batch-size warnings in the log, coordinator write latency in `proxyhistograms`, dropped mutations.

### Counters, collections, frozen types

Counters: an increment is not idempotent, so a timeout leaves the outcome unknown and a retry can double count; disable speculative execution and automatic retries for them, keep them in a table with only counters, accept approximate values. When exact totals matter, append event rows and aggregate. Collections: for small, bounded sets (the module warns at 100 items or 10 KiB per collection); the whole collection is read with the row. Non-frozen collections update per element but overwrite = tombstones; `frozen<...>` is one cell, replaced whole, no per-element update. Large or growing collections belong in clustering rows.

### Paging and token-range scans

Read big results in pages (the driver's fetch size, typically a few thousand rows), carrying the paging state; `LIMIT` caps the total, it is not a page size. Never `SELECT count(*)` over a table as a health check. A full scan or export is split by token range: `WHERE token(pk) > ? AND token(pk) <= ?` over many ranges, run in parallel and throttled, or use the bulk tools (`dsbulk`, Spark connector). A scan competes with live traffic: run it off peak with the owner's agreement.

### Consistency levels

Choose per query. With replication factor RF, a read sees the latest acknowledged write when R + W > RF: RF 3 with QUORUM (2) reads and writes overlaps by one replica. LOCAL_QUORUM does the same inside the local datacenter and avoids cross-datacenter latency; QUORUM spans every datacenter; EACH_QUORUM waits for a quorum in each datacenter on writes (slow, fails when a remote site is down; verify read support). ONE or LOCAL_ONE is fastest and can return stale data; ANY (writes) can succeed with only a stored hint. Higher levels add latency and reduce availability: with RF 3, QUORUM tolerates one replica down, ALL none. Consistency here is last-write-wins on timestamps, NOT isolation - concurrent writers need LWT or a single-writer design, and client clock skew can let an older write win. Evidence: `proxyhistograms` per level, dropped mutations, `UnavailableException` rates. Check the keyspace is `NetworkTopologyStrategy` (the module disables SimpleStrategy).

### Compaction strategy per workload

| Strategy | Fits | Wrong-fit symptom (evidence) |
|---|---|---|
| SizeTiered | write-heavy, general, updates spread over time | many SSTables per read; space needs up to roughly double during compaction |
| Leveled | read-heavy, small partitions, frequent updates | pending compactions climb under write load; high write amplification (`CassandraPendingCompactions`) |
| TimeWindow | append-only time series with TTL, no updates or deletes of old data | out-of-order writes or repair of old windows spread data across windows, SSTables per read grow, expired data lingers |
| Unified (5.0) | one strategy tuned by scaling parameters to behave size-tiered or leveled | 5.0 still defaults new tables to size-tiered unless `default_compaction` is set; verify UCS default parameters and migration steps in the 5.0 release notes before switching |

Change strategy with `ALTER TABLE ... WITH compaction`; moving to leveled (for example from size-tiered) re-levels all existing data: heavy I/O and temporary disk. Try the strategy on ONE node first (it can be set per node through JMX: verify) before the schema change. It triggers compaction work cluster-wide: do it off peak, one table at a time, and watch `compactionstats`. In this module the classifier allows the compaction class option in a migration. Prove with SSTables per read and pending tasks before and after, after the new strategy has had time to reshape the data.

### Repair

Replicas that miss a write (down, dropped, over the hint window, default three hours: verify `max_hint_window`) converge only through hints, read repair and anti-entropy repair. If a node misses a delete and the tombstone is purged elsewhere after `gc_grace_seconds` without a repair in between, that node's old copy is read back as live: deleted data returns. Rule: complete a repair of every token range within `gc_grace_seconds`. `nodetool repair -pr` repairs only the node's primary ranges, so it must run on EVERY node of EVERY datacenter to cover the ring (the module states the same for 3+ nodes); a scheduler such as Cassandra Reaper does this. `nodetool repair` is incremental by default (reliable from 4.0: verify); use `--full` after an incremental-repair problem, after restoring data, or when repaired and unrepaired sets may be inconsistent. A node that was down longer than `gc_grace_seconds` must be wiped and replaced, never restarted and repaired: its stale copies would resurrect deleted data. Evidence: last repair time per table, `CassandraReadRepairHigh`, dropped mutations, hints backlog. Lowering `gc_grace_seconds` shortens the deadline.

### Driver-side issues that look like database issues

- Token-aware routing off or a wrong load-balancing policy: every request takes an extra hop; `proxyhistograms` far above local latency. Use the token-aware, datacenter-aware policy and set the local datacenter.
- Unprepared statements built with string concatenation: parse cost and cache churn. Prepare once, bind values.
- Speculative execution only for idempotent reads (never counters, LWT, list appends): it multiplies load when the cause is a slow cluster.
- Timeouts: the client timeout must be above the server's request timeout (a few seconds by default for reads: verify), or the client retries while the server still works. Retry policies that retry non-idempotent writes duplicate effects.
- Page size too large, connection pool too small, or one coordinator pinned: client-side metrics first, trace second.

## Symptom, evidence, cause, fix

| Symptom | Evidence | Likely cause | Fix (cheapest first) |
|---|---|---|---|
| One key slow, others fast | `toppartitions` skew; partition size p99 | hot or wide partition | add a bucket or hash shard to the key; cache the hot read |
| Read latency grows with time | partition size and cell count p99 rising | unbounded partition | time bucket, new table, backfill |
| Reads slow after deletes | trace tombstone cells; tombstones per slice | tombstone-heavy partition | clustering bound, unset not null, TWCS buckets, repair-gated `gc_grace_seconds` |
| Query needs `ALLOW FILTERING` | trace scans many rows | table not built for this query | a table keyed for it; SAI only with the partition key |
| Write timeouts on conditional writes | CAS timeouts, proxy write latency | LWT contention | single writer, remove the condition, or per-key queue |
| Latency spikes, dropped mutations | `tpstats` dropped, GC alert | overload, GC, or compaction debt | cut load, fix partition shape, then capacity |
| Deleted rows reappear | repair age above `gc_grace_seconds` | missed repair | repair now, then schedule |
| Many SSTables per read | histogram p99, pending compactions | wrong strategy | strategy change per table |
| Stale reads | ONE or LOCAL_ONE in use | R + W <= RF | LOCAL_QUORUM both ways, if latency allows |
| Client slow, server fast | coordinator vs local latency, client metrics | driver config | token-aware policy, prepared statements, timeouts |

## What an SQL-trained reader gets wrong first

Expecting an optimiser to pick an index: there is one path per table. Adding `WHERE` columns freely, then reaching for `ALLOW FILTERING`. Treating `INSERT` and `UPDATE` as different: both are upserts. Normalising: here duplication across tables is the design. `count(*)`, `ORDER BY` an arbitrary column, `OFFSET`, joins and foreign keys do not exist or do not scale. `IN` is a multi-partition fan-out. `DELETE` is a write that adds work to every later read. Expecting transactions and isolation from consistency levels. Assuming a null is harmless. Changing a primary key in place. ScyllaDB divergences only where advice changes: partition and row size diagnostics come from its `system.large_partitions/large_rows/large_cells` tables; materialized views are supported but verify their current status; there is no JVM, so GC findings do not apply; use its own repair manager and `nodetool` subset (verify the command exists).

## Prove it

Same statement, same key values and consistency, on comparable data and a warm node: compare the trace (rows read versus returned, SSTables merged, tombstone cells, elapsed) and `tablehistograms` percentiles before and after; for a design change, confirm each query still binds a whole partition key (the module's `query_check.py` does this for declared queries). State what was NOT measured: multi-node consistency behaviour, repair timing, production partition distribution, and write amplification of the second table. A one-node trace proves shape only.

## Gaps to check before claiming

Multi-node topology and replication settings, repair scheduling, failure behaviour of the real cluster under load, SAI adoption and Unified compaction migration, ScyllaDB specifics, the retry and consistency policy in each client, and a restore drill beyond the module's single-node one. State each as a gap row, never as a settled answer.
