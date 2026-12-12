---
id: materialised-view-refresh-strategy
cite: paper:large-scale-incremental-processing
evidence: moderate
thresholds: derived
decision: whether a precomputed table (rollup, summary, search document) is rebuilt in full on a schedule, updated incrementally from changes, or not precomputed at all
tools: db-postgres, db-clickhouse, broker-kafka, cache-patterns
related: derived-data-and-reprocessing, batch-pipeline-design, incremental-processing-with-notifications
---
## When
Preconditions: You know the source size, the share of rows changed per refresh interval, the freshness the readers need in seconds, and the cost of the query when run directly. [own: the changed share decides full versus incremental]
Scale: A full rebuild costs source size per run; incremental costs about the changed share of that. At 2 percent of rows changing per hour, 24 full rebuilds a day do about 50 times the work of one day of changes. [own: 24 x 100 / (24 x 2) arithmetic on an assumed change rate]
## Choose
- If the direct query meets the latency target at 10x today's data, do not precompute; the view is a second copy to keep correct. [own: headroom factor guards against growth]
- If staleness of minutes to hours is fine and the changed share is above about 30 percent, rebuild in full on a schedule into a new table and swap it in; failure leaves the old one serving. [own: above that share incremental bookkeeping saves little] [tools: db-postgres]
- If freshness must be seconds and the changed share is small, update incrementally from the change stream instead of re-reading the source, as the incremental-processing paper argues when freshness matters. [cite: paper:large-scale-incremental-processing] [tools: broker-kafka]
- Maintain such a view by applying deltas keyed by the group the row belongs to (add the new value, subtract the old). [own: a delta keeps the aggregate current without rereading the group] [tools: broker-kafka]
- Keep a periodic full rebuild beside an incremental view and diff the two; incremental logic drifts after bugs, schema changes and missed events. [own: only a rebuild can prove the incremental result] [tools: db-clickhouse]
- Record the source position each refresh covers, so readers and checks know the as-of time. [own: freshness is only a claim without a position]
## Avoid
- Incremental maintenance of an aggregate that is not invertible (a distinct count, a median) with plain deltas. [own: removing one row cannot be undone from the aggregate alone]
- Refreshing in a way that blocks readers for the whole build: in PostgreSQL a plain REFRESH blocks reads for its duration, while CONCURRENTLY needs a unique index and costs more; for a long build write a new table and swap it in. [own: readers must see either the old or the new view] [tools: db-postgres]
- A view whose refresh time exceeds its refresh interval. [own: runs overlap and pile up]
## Trade-offs
Full rebuild is simple and correct and costs compute; incremental is cheap and fresh and costs correctness work; skipping the view costs query time on every read.

Reversal trigger: Move from full to incremental refresh when a full rebuild exceeds 25% of its interval; do not precompute when a view serves fewer than 10 reads per refresh. [own: a quarter of the interval makes full rebuilds fragile]

## Failure modes
- View drifts from source. Detect with the periodic diff, mismatched keys above 0.
- Refresh duration approaching its interval. Detect with duration over interval ratio above 0.5.
- Stale view served silently. Detect with as-of lag in seconds against the freshness target.
## Alternatives
- Native materialised views and refresh, in db-postgres.
- Incremental aggregating tables, in db-clickhouse.
- Stream-fed incremental view, see stream-joins-and-state, on broker-kafka.
- Materialised view as a cache, as a contract in cache-patterns (refresh bound, atomic swap, change-log horizon, idempotent apply, read-your-writes wait, aggregates, 27 vectors): wins when the question is what a precomputed view may promise a reader; it does not refresh anything, and the reference is an oracle for the vectors, not a library to ship.
