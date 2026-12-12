---
id: analytical-scan-serving-architecture
cite: paper:dremel
evidence: strong
thresholds: derived
decision: how to organise storage, execution tree and intermediate data for interactive scans over very large, possibly nested, datasets
tools: db-clickhouse
related: separate-compute-from-storage-warehouse, oltp-vs-analytics-store, columnar-storage-layout, queryable-freshness-contract
---
## When
Preconditions: Queries are scans with aggregation over a few columns of wide or nested records, data is append-mostly, and the target is seconds, not hours. [own: the access pattern is the entry condition]
Scale: Above about 1 TB scanned per query, one node stops being enough; below 100 GB one columnar node usually is. [own: planning figure, assuming about 10 GB/s per node across all cores on compressed columns, 100 GB takes about 10 s]
## Choose
- Store nested records column by column with repetition and definition levels so a query reads only the fields it names and the record structure can be rebuilt. [cite: paper:dremel]
- Execute through a tree: the root rewrites the query, intermediate servers aggregate partial results, leaves scan tablets in parallel. [cite: paper:dremel]
- Add an aggregation layer to the tree only for reductions that are associative and commutative and shrink the data, group each layer's inputs by network proximity (same machine, then rack) to cut cross-rack traffic, and size the layer at run time because intermediate data volume is unknown beforehand. [cite: paper:dryad]
- Decouple storage from compute and move shuffle into its own in-memory service, so workers scale with the query and not with the data held. [cite: paper:dremel-2]
- Use the batch map-and-reduce model for hours-scale transformations where task restart and disk materialisation between stages is the right trade. [cite: paper:mapreduce]
- Run the engine directly over open-format files in object storage when several tools must read the same data; the lakehouse argument is one copy and one metadata layer. [cite: paper:lakehouse]
- Start on one columnar node and move to a tree only past the scale line above. [own: a tree brings coordination and failure handling the data may not need] [tools: db-clickhouse]
- For aggregated tables fed continuously, write immutable versioned deltas, merge them in the background, and let queries read one committed version, so ingest never blocks reads. [cite: paper:mesa]
## Avoid
- Selecting every column of a wide table. [own: columnar cost grows with the number of columns touched]
- Using the scan engine for point lookups by key. [own: each lookup touches column files per field and loses to a row store]
## Trade-offs
Stragglers in the leaves set the latency of a tree; duplicate scheduling of slow tablets reduces it at the price of extra work.

Reversal trigger: Add duplicate scheduling of a slow tablet when the slowest 1% of leaf tasks take more than 3 times the median; drop it when the extra work exceeds 10% of cluster CPU. [own: 3 times the median marks a task as a straggler, not noise]

## Failure modes
- Straggler leaf stretches p99. Detect with per-leaf task time against the median.
- Shuffle memory exhausted. Detect with shuffle buffer usage per query.
- Skewed partition. Detect with bytes per partition spread.
## Alternatives
- Single-node columnar store, db-clickhouse: wins up to the scale line.
- Row store with materialized views, db-postgres: wins for small analytics beside OLTP.
