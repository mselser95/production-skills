---
id: columnar-storage-layout
cite: paper:design-implementation-modern-column
evidence: strong
thresholds: derived
decision: whether analytical data is stored column by column with compression, and how it is sorted and partitioned
tools: db-postgres
related: oltp-vs-analytics-store, analytical-query-execution, blob-and-object-storage, time-series-storage
---
## When
Preconditions: Queries scan many rows but few columns, writes arrive in batches or appends, and you can name the one or two columns most filters use. [own: access pattern preconditions, a judgement call of this card]
Scale: Column layout pays off when queries touch under 20% of the columns and scan over 1 million rows. [own: planning figures, a judgement call of this card]
## Choose
- Store wide fact tables columnar, sorted by the most common filter column, so scans skip blocks by min and max values. [cite: paper:c-store]
- Use dictionary and run-length encoding for low-cardinality columns; expect 5 to 10 times smaller than the row form for typical event data. [own: planning range, measure on a sample]
- Batch writes: load blocks of 100000 rows or more, or write to a small row buffer merged later. [own: block size figure, a judgement call of this card]
- Partition by time (day) so old data drops by deleting a partition, and so queries prune. [own: pruning rule, a judgement call of this card] [tools: db-postgres]
- Keep the operational store row oriented and feed the column store from change capture. [own: separation rule, a judgement call of this card]
- Process in vectors of about 1000 values per call rather than row at a time. [cite: paper:everything-you-always-wanted]
## Avoid
- Point updates on a column store as the main workload. [own: wrong tool, a judgement call of this card]
- Sorting by a high-cardinality unique id unrelated to filters. [own: no pruning, a judgement call of this card]
## Trade-offs
Buys scan speed and storage size; costs write latency and point lookups. Reverse when over 30% of queries fetch single rows by key.
## Failure modes
- Small files from frequent tiny writes slow scans. Detect with file count per partition and median file size.
- Skewed partitions. Detect with partition size spread above 10 times.
- Compression falls after a schema change. Detect with bytes per row over time.
## Alternatives
- Row store with partitioning and indexes, built with db-postgres.
- Embedded analytical engine over files, none in tree.
- Object storage with columnar files, see blob-and-object-storage; none in tree as a module.
