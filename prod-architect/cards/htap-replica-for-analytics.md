---
id: htap-replica-for-analytics
cite: paper:tidb
evidence: moderate
thresholds: derived
decision: whether analytical queries over live transactional data run on a columnar replica fed from the same replication log, on a separate warehouse loaded by a pipeline, or on the transactional primary itself
tools: db-postgres, db-clickhouse, broker-kafka
related: oltp-vs-analytics-store, change-data-capture, shared-storage-replicas-for-relational-primary, long-read-snapshot-and-vacuum-horizon, versioned-batch-merge-warehouse, queryable-freshness-contract
---
## When
Preconditions: Analytical queries need data fresher than a batch pipeline can give (seconds rather than hours), they scan large ranges, and running them on the primary hurts transaction latency. [own: freshness plus isolation is the HTAP case]
Scale: Consider it when analytics must be fresher than about 1 minute and scans read more than about 1 million rows each; with hourly freshness a pipeline to a warehouse is simpler. [own: hourly batches meet most reporting needs]
## Choose
- Add a columnar copy of the data as a non-voting replica that follows the transactional log asynchronously, so analytics read fresh data without slowing commits. [cite: paper:tidb]
- Serve consistent analytical reads from that replica by having it ask the leader for its current commit index, apply the log up to that index, and then read the snapshot at the query's timestamp, instead of reading whatever it has applied. [cite: paper:tidb]
- Run analytical work on separate hardware from the transactional replicas so a large scan cannot steal their CPU or I/O. [cite: paper:tidb]
- Let the planner choose per query between the row store and the column store, based on the access pattern. [cite: paper:tidb]
- Without an HTAP database, approximate it with change data capture from the primary into a column store, and publish the lag as a freshness number in the dashboard. [own: users need to know how old the numbers are] [tools: broker-kafka, db-clickhouse]
- Keep analytical replicas out of failover; they exist for reads and must never become the primary. [own: a columnar learner cannot serve OLTP writes]
- Let each consuming client or table configure its own staleness bound against the replica, instead of one bound for everyone; the strict consumers pay the cost of fresher reads. [cite: paper:napa]
## Avoid
- Running large scans on the transactional primary at peak; they compete for buffer cache and I/O with every commit. [own: scans evict hot pages from cache] [tools: db-postgres]
- Promising zero-lag analytics; asynchronous replicas always trail, and a consistent read waits for them to catch up. [own: a consistent read pays the lag as latency]
- Adopting a new HTAP database just for dashboards that are fine with hourly data. [own: migration cost outweighs freshness gain]
## Trade-offs
A columnar replica from the same log gives fresh, consistent analytics with isolated resources, at the cost of a store that does both jobs, more replicas and a planner you must trust. A separate warehouse decouples schemas and scales independently but trails by the pipeline delay. Reverse toward a warehouse when analytical schemas diverge from transactional ones or freshness of an hour is enough; reverse toward an HTAP replica when product features, not reports, need second-level fresh aggregates.

Reversal trigger: Move analytics to a separate warehouse when replica analytic queries delay replication apply by over 5 s at p99 or data exceeds the columnar replica's disk. [own: 5 s of apply delay breaks read-your-writes for most readers]

## Failure modes
- Columnar replica lag grows under write bursts, so consistent reads wait. Detect with replica apply lag and analytical read wait time.
- Planner sends a point lookup to the column store or a scan to the row store. Detect with per-query engine choice and latency outliers.
- Analytical load leaks onto transactional nodes. Detect with CPU and I/O on transactional replicas during analytical peaks.
## Alternatives
- Change data capture into a column store, built with broker-kafka and db-clickhouse: wins for most teams.
- Read replica of the relational primary for moderate reporting, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): wins for small scans.
- Raft-based HTAP database with columnar learners: none in tree.
