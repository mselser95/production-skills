---
id: separate-compute-from-storage-warehouse
cite: paper:snowflake-elastic-data-warehouse
evidence: moderate
thresholds: derived
decision: whether a warehouse keeps data on the compute nodes or in shared object storage that stateless compute clusters read
tools: db-clickhouse
related: analytical-scan-serving-architecture, oltp-vs-analytics-store, blob-and-object-storage, columnar-storage-layout
---
## When
Preconditions: Several workloads (loading, dashboards, ad hoc analysts) share one data set and need to scale and fail independently; the data lives in an object store or can be placed in one. [own: independent scaling is only worth a cache miss if workloads differ]
Scale: Data of tens of terabytes, or concurrent users above what one cluster serves at your latency target; below that a single node is simpler. [own: planning range, assuming one node holds the working set] Numeric bar: 10 TB or more, or over 20 concurrent queries. [own: ten terabytes outgrows local disks, twenty queries outgrow one cluster]
## Choose
- Keep the table data as immutable files in the shared object store and make compute clusters stateless readers of them; resize, pause or replace a cluster without moving data. [cite: paper:snowflake-elastic-data-warehouse]
- Give each workload its own compute cluster over the same files, so a heavy load job does not slow an interactive dashboard. [cite: paper:snowflake-elastic-data-warehouse]
- Cache hot files on the local disks of the compute nodes, since object-store reads are slower and billed per request; size the cache for the working set. [cite: paper:snowflake-elastic-data-warehouse]
- Record min and max values per column for every file in a metadata service and skip files whose range excludes the filter. [cite: paper:snowflake-elastic-data-warehouse]
- Keep three kinds of state in three places: file data in the object store, metadata in a replicated store, and cache on compute. [own: each kind has a different loss cost and recovery path]
- Treat an update as writing new files and switching the metadata pointer; old versions then serve snapshot reads until they are dropped. [cite: paper:snowflake-elastic-data-warehouse]
## Avoid
- Local-disk-resident data in a cluster that you want to resize often: every resize shuffles data. [own: data on the node ties capacity to compute]
- Small-file ingestion: many tiny immutable files bloat metadata and slow pruning; batch loads into larger files. [own: file count drives metadata size and listing time]
## Trade-offs
Shared storage buys elasticity and workload isolation, and costs cold-cache latency and per-request object-store charges; a shared-nothing cluster is faster on a warm working set and slower to resize. Reverse to local storage when the working set fits in one node's memory and the workloads never run concurrently.

Reversal trigger: Keep data on compute nodes when the working set is under 10 TB and one cluster meets concurrency under 20 queries; separate compute above that. [own: 10 TB is where local disks stop holding the working set]

## Failure modes
- Cold cache after resize makes the first queries slow. Detect with cache hit ratio per cluster after scaling events.
- Metadata store becomes the bottleneck. Detect with metadata request latency and queue depth.
## Alternatives
- Columnar server with local data and replicas, built with db-clickhouse.
- Object store plus a query engine: none in tree.
