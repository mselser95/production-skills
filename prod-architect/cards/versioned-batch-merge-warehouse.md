---
id: versioned-batch-merge-warehouse
cite: paper:mesa
evidence: moderate
thresholds: derived
decision: how an analytical store absorbs a continuous stream of updates into aggregated tables, with versioned deltas merged in the background, while queries keep reading a consistent version
tools: db-clickhouse, db-postgres
related: htap-replica-for-analytics, columnar-storage-layout, derived-data-and-reprocessing, queryable-freshness-contract
---
## When
Preconditions: Facts arrive continuously, queries read pre-aggregated tables keyed by dimensions with a defined aggregation per metric (sum, max), and a query must see a complete version, never half of one. [own: aggregation function must be associative so deltas can merge in any grouping]
Scale: More than 1000 updates per second per table, with query freshness measured in minutes, not milliseconds. [own: planning figure; below it a single database upsert path is simpler]
## Choose
- Load updates as immutable, sorted, versioned delta files, and have a background process merge deltas into larger ones so read cost falls without blocking writes. [cite: paper:mesa]
- Make a version visible to queries once a quorum of the instances has incorporated it, consistently across every table it touches; lagging instances catch up in the background and do not hold visibility back. [cite: paper:mesa]
- Hold query results for the latest committed version, and let a slow query keep an older version alive until it finishes; delay deleting merged-away deltas until no query reads them. [cite: paper:mesa]
- Define a table as an aggregation of another, with its own sort key, so common query shapes read a small sorted structure. [cite: paper:mesa]
- Set the merge schedule from read amplification: alert when the delta count per table exceeds what a query can scan in its latency budget. [own: each unmerged delta adds one extra sorted read per query]
## Avoid
- Updating rows in place in a columnar store at high rate; each small update rewrites a large block. [own: block rewrite cost scales with block size, not update size]
- Using a non-associative metric (a ratio, a distinct count stored as a number) as a stored aggregate; merges give wrong totals. [own: a ratio of sums differs from a sum of ratios]
## Trade-offs
Large sequential writes and cheap reads trade for a visibility delay equal to the batch plus commit time, and for background merge work competing with queries. Reverse to a transactional replica when users need to read their own write within a second.

Reversal trigger: Merge in larger batches when delta parts per partition exceed 100 or reads slow by over 2 times; return to direct updates when update volume is under 1% of rows per day. [own: 100 parts per partition slows every read's merge]

## Failure modes
- Merge falls behind and query latency climbs. Detect with delta count per table and p99 scan time.
- Too few instances incorporate new versions, so the quorum stalls and visibility stops. Detect with latest committed version age and count of up-to-date instances.
## Alternatives
- ClickHouse merge-tree tables with aggregating engines, built with db-clickhouse.
- A replica of the transactional database for fresher but smaller-scale reads, a PostgreSQL technique (the db-postgres module ships one server and no replication topology).
