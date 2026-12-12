---
id: approximate-distinct-counting
cite: paper:hyperloglog
evidence: strong
thresholds: derived
decision: whether distinct counts (unique users, unique keys) are computed exactly from stored identifiers or estimated from a fixed-size probabilistic sketch that can be merged across time windows and shards
tools: cache-redis, db-clickhouse, db-postgres
related: time-series-storage, oltp-vs-analytics-store, analytical-query-execution
---
## When
Preconditions: The question is how many distinct items appeared, a relative error of about 1 % is acceptable, and counts must be combined across shards, hours or segments. [own: mergeability across windows is the deciding property]
Scale: Exact sets cost memory per distinct item, so 100 million ids of 16 bytes need about 1.6 GB per window; a sketch with 16384 registers stays near 12 KB at roughly 0.8 % standard error. [own: 1.04 / sqrt(16384) is about 0.0081, and 16384 x 6 bits is 12 KB]
## Choose
- Estimate distinct counts with a sketch that hashes each item and keeps, per register, the longest run of leading zero bits seen, so memory stays fixed whatever the stream size. [cite: paper:hyperloglog]
- Pick the register count from the error you can accept: the relative standard error falls as one over the square root of the register count. [cite: paper:hyperloglog]
- Merge sketches by taking the per-register maximum, which lets you store hourly sketches per shard and combine them into any day or segment later. [cite: paper:hyperloglog]
- Store one sketch per time bucket and dimension in the analytics store rather than raw ids, when the same distinct-count question is asked over many ranges. [own: merging stored sketches avoids rescanning ids] [tools: db-clickhouse]
- Use the in-memory sketch type of the cache for live counters such as unique visitors per page in the last hour. [own: fixed 12 KB per key bounds cache memory] [tools: cache-redis]
- Keep exact counts where the number is billed, audited or compared with a contract. [own: estimates cannot settle money disputes] [tools: db-postgres]
## Avoid
- Subtracting or intersecting sketches to answer how many users did A but not B; the error of a difference can exceed the answer when the overlap is small. [own: absolute errors add while the true difference may be small]
- Averaging distinct counts across shards or days instead of merging sketches; users present in several buckets are counted again. [own: a plain sum counts repeat visitors once per bucket]
- Very small cardinalities where an exact set is cheaper and exact. [own: below a few thousand items the exact set costs less memory]
## Trade-offs
Sketches give fixed memory, cheap merges and constant-time updates, at the cost of a known relative error and no ability to list or delete individual items. Exact sets give exact answers and membership but grow with cardinality and are costly to merge across windows. Reverse toward exact counts when an estimate drives money or when deletion of a user's data must remove them from the count.

Reversal trigger: Return to exact counting when the set holds under 1 million items, or when the error bar of about 2% (sketch with 2^14 registers) breaks a billing or audit use. [own: 2^14 registers give a standard error near 0.8 percent by the sketch formula, rounded up for merges]

## Failure modes
- Estimates drift because the hash input changed format (case, whitespace) between producers. Detect by comparing a sketch estimate with an exact count on a daily sample.
- Sketches with different register counts merged. Detect with a precision field stored beside each sketch and a check before merge.
- A user's erasure request cannot remove them from historical sketches. Detect in the privacy review by listing sketch-backed metrics with personal ids as input.
## Alternatives
- Sketch columns aggregated in a column store, built with db-clickhouse: wins for dashboards over many ranges.
- Sketch keys in an in-memory cache, built with cache-redis: wins for live counters.
- Exact count distinct in the relational store, built with db-postgres: wins for small or billed counts.
