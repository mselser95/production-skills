---
id: oltp-vs-analytics-store
cite: paper:design-implementation-modern-column
evidence: moderate
thresholds: derived
decision: keep analytical queries off the transactional store and pick replica, embedded engine, columnar warehouse or lakehouse by data size and freshness need
tools: db-postgres, db-clickhouse
related: single-node-before-distributed, observability-from-day-one, analytical-query-execution, analytical-scan-serving-architecture, columnar-storage-layout, dataframe-and-array-data-model, embedded-vs-server-relational-store, managed-vs-self-hosted-data-system, open-table-format-on-object-store, search-index-vs-database, separate-compute-from-storage-warehouse, time-series-storage, approximate-distinct-counting, htap-replica-for-analytics
---
## When
Preconditions: Reports or exploration scan many rows and few columns, while the primary serves short transactions with a latency target. Checkable state: scan query share of primary CPU, the freshness budget in minutes, and total data size in gigabytes.
Scale: Pick by size: below about 1 TB [own: one box with an embedded engine handles this] a replica or embedded engine is enough; between 1 TB and 10 TB [own: planning figure tuned per workload] a columnar warehouse; above that, or with many consumers, an open table format on object storage.
## Choose
- When analytics need data seconds old, a columnar replica that follows the transactional replication log on separate hardware avoids both a pipeline delay and scans on the primary. [cite: paper:tidb]
- Store analytical data by column, so a query reads only the columns it needs and compresses well, and run it with vectorized execution. [cite: paper:design-implementation-modern-column] [cite: paper:c-store]
- For small data and one team, run an embedded analytical engine in process over exported files or a replica snapshot, with no cluster. [cite: paper:duckdb]
- For multi-user warehouse use, separate storage from compute so each scales alone, and give each workload its own compute. [cite: paper:snowflake-elastic-data-warehouse]
- For shared raw data with ACID tables over object storage, use an open table format with a transaction log, and one copy serving both BI and data science. [cite: paper:lakehouse] [cite: paper:delta-lake]
- Use nested columnar layout and tree-style aggregation when queries scan huge semi-structured data interactively. [cite: paper:dremel] [cite: paper:dremel-2]
- Feed the analytics store from change capture or periodic export and publish the lag as a metric. [own: freshness must be a measured contract] [tools: db-postgres]
```ini
# standby serving analytics
max_standby_streaming_delay = 5min
hot_standby_feedback = off
```
- Give a workload its own engine only when its access pattern differs sharply from short transactions (column scans, streams, text, arrays) and the specialised engine is measurably much faster on your own data; when the gap is small, the second system's synchronisation and operations cost outweigh it. [cite: paper:one-size-fits-all]
## Avoid
- Running long scans on the primary during peak write hours. [own: scans evict hot pages and hold back vacuum]
- Long scans on a hot standby with default settings, since they are either cancelled by replay conflicts or, with feedback on, bloat the primary. [own: standby conflict behaviour of the transactional database] [tools: db-postgres]
- Choosing a distributed warehouse for data that fits on one disk. [cite: paper:scalability-but-cost]
## Trade-offs
A replica is the cheapest option but shares the row layout and its scan cost, and with the standby delay setting above it can lag by up to 5 minutes. Columnar stores speed scans by orders of magnitude and are poor at single-row updates. Each hop adds lag and a pipeline to maintain. An embedded engine saves operations at the price of a single-process limit.
Reverse when the embedded engine on a replica snapshot meets the freshness budget and the data fits one box; then skip the warehouse.

Reversal trigger: Move analytics to a columnar store when queries scan over 10 million rows or data exceeds 1 TB; use a replica below that. [own: assuming 5 GB per second of scan throughput per node, 1 TB takes 200 seconds, past interactive use; real throughput on your hardware moves the cut-off]

## Failure modes
- The primary degrades when a dashboard runs a scan. Detect it with primary p99 latency correlated to analytical query starts.
- The warehouse silently drifts from the source. Detect it with a reconciliation count per table and a freshness lag alert above the budget.
- Cost grows unbounded with ad hoc queries. Detect it with bytes scanned per user per day and a quota alert.
## Alternatives
- Read replica of the transactional database, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): wins for small data and a freshness budget of seconds.
- Embedded engine over exported files, built with db-postgres as the source: wins up to one box of data and a freshness budget of hours.
- Columnar store, built with db-clickhouse as one separate server (single node, no Keeper, no replication; its README states what changes to scale out): wins when the data fits one box and scans outgrow a replica, with a freshness budget of minutes. Ingestion is the application's, in large batches; the tree ships no feed from db-postgres (no CDC).
- Open table format on object storage (lakehouse): none in tree; build outside the module set, feeding from db-postgres.
