---
id: columnar-storage-layout
cite: paper:design-implementation-modern-column
evidence: strong
thresholds: derived
decision: whether analytical data is stored column by column with compression, and how it is sorted and partitioned
tools: db-clickhouse
related: oltp-vs-analytics-store, analytical-query-execution, blob-and-object-storage, time-series-storage, dataframe-and-array-data-model, analytical-scan-serving-architecture, batch-pipeline-design, parallel-scan-work-distribution, separate-compute-from-storage-warehouse, versioned-batch-merge-warehouse
---
## When
Preconditions: Queries scan many rows but few columns, writes arrive in batches or appends, and you can name the one or two columns most filters use. [own: column layout only helps when unread columns can be skipped]
Scale: Bytes read per query are rows x width of the columns touched, so a query touching 5 of 50 equal-width columns reads about a tenth of what a row layout reads, before compression. [own: arithmetic on equal column widths]
## Choose
- Store wide fact tables column by column, sorted on the most common filter column, so each block's min and max values let scans skip blocks. [cite: paper:c-store]
- Use dictionary and run-length encoding for low-cardinality or sorted columns; measure the ratio (row bytes / columnar bytes) on a real sample, as it depends on cardinality and sort order. [own: ratio is data dependent, so it is measured not assumed]
- Size a column block so one read amortises the access latency: block bytes at least throughput x first-byte latency (500 MB/s x 0.1 ms is 50 KB on local SSD; 100 MB/s x 50 ms is 5 MB on object storage). [own: arithmetic on assumed device figures]
- Partition by time (day) so old data drops by deleting a partition and queries prune by date. [own: partition drop is metadata only] [tools: db-postgres]
- Keep the operational store row oriented and feed the column store from change capture. [own: keeps the two access patterns from fighting for one layout]
- Process values in vectors sized to fit the CPU cache (a few thousand 8-byte values is tens of KB) rather than one row at a time. [cite: paper:everything-you-always-wanted]
- Pick the vector length so that one operator step's input and output vectors fit in the cache level nearest the core: too short and the per-call interpretation cost returns, too long and intermediates spill to main memory and the gain is lost; measure throughput at several lengths on the target hardware. [cite: paper:monetdb-x100]
## Avoid
- Point updates on a column store as the main workload. [own: one row update touches every column file]
- Sorting by a unique id unrelated to filters. [own: block min and max become useless for pruning]
## Trade-offs
Buys scan speed and storage size; costs write latency and point lookups. Reverse when a large share of queries fetch single rows by key; count them from query logs.

Reversal trigger: Return to row storage when over 20% of queries fetch single rows by key, counted from query logs, or when write latency p99 exceeds 1 s. [own: a fifth of key lookups already hurts a column layout's point reads]

## Failure modes
- Many small files from frequent tiny writes slow scans. Detect with file count per partition and median file size against the block-size target.
- Skewed partitions. Detect with the ratio of largest to median partition size.
- Compression degrades after a schema change. Detect with bytes per row over time.
## Alternatives
- Row store with time partitioning and indexes, built with db-postgres; the module pins a time-series extension image, but this card does not rely on its compression.
- Server columnar store with sorted parts and a partition key, built with db-clickhouse: wins when scans read few columns of many rows and one server holds the data.
- Embedded analytical engine over files, none in tree.
- Object storage with columnar files, see blob-and-object-storage; none in tree as a module.
