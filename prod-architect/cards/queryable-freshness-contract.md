---
id: queryable-freshness-contract
cite: paper:napa
evidence: moderate
thresholds: derived
decision: whether each analytical query is promised a freshness bound that the system pays for by how much of the incremental work is done at write time, in the background, or at query time
tools: db-clickhouse
related: versioned-batch-merge-warehouse, htap-replica-for-analytics, analytical-scan-serving-architecture, tail-latency-and-fanout
---
## When
Preconditions: Different consumers of one table want different tradeoffs (a dashboard accepts old data and wants fast answers, an audit job wants the latest data and accepts waiting), and fresh data arrives in small unmerged pieces. [own: a single freshness setting forces the strictest consumer's cost on everyone]
Scale: Query latency target under 1 s for most reads while ingest runs continuously, with materialised views over more than 1 table. [own: planning range for interactive dashboards]
## Choose
- Expose freshness as a per-table or per-client setting that picks how far the queryable timestamp must have advanced; a query is served from consolidated data plus the unmerged deltas up to that timestamp, and nothing above it can be queried. [own: freshness is bought by advancing the queryable timestamp sooner, which leaves more unmerged deltas for queries to merge, so the cost moves to query time]
- Keep a queryable timestamp per table or view: the newest point up to which the data is complete and consistent; every query reads at or below it, and nothing above it can be queried. [cite: paper:napa]
- Bound the not-yet-merged tail: when its size passes a threshold, apply back-pressure on ingest rather than letting query latency rise without limit. [own: unbounded tail turns every fresh query into a large scan]
- Tell users the actual freshness returned in the response, not only the requested one. [own: silent staleness makes a wrong decision look like fresh data]
- Pay the view maintenance cost only for views a measured query pattern uses; drop views with no reads in a review period. [own: each view multiplies write and storage cost]
## Avoid
- One global freshness setting for all queries. [own: the strictest consumer sets the cost for all]
- Treating the freshness bound as exact; it is a target, measured from commit time to the queryable timestamp. [own: the bound covers background consolidation, which can run late]
## Trade-offs
Predictable query latency with a choice of staleness costs extra storage for views and a planner that must know freshness per view. Reverse to a single consolidated table when all consumers accept the same lag.

Reversal trigger: Tighten a freshness bound when over 1% of queries are served older than promised; relax it when meeting it costs over 20% more write-time work. [own: one percent of queries over promise is a breach by most SLO terms]

## Failure modes
- Tail of unmerged data grows and fresh queries slow. Detect with unmerged tail size and fresh-query p99.
- A view silently stops updating. Detect with per-view watermark age against its promise.
## Alternatives
- Materialised views with scheduled refresh in db-clickhouse; see also versioned-batch-merge-warehouse.
- none in tree for a freshness-aware planner.
