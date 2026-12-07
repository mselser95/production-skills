---
id: sharded-secondary-indexes-and-routing
cite: paper:cassandra
evidence: moderate
thresholds: derived
decision: how queries on non-key attributes are served in a partitioned store, and how requests find their shard
tools: db-postgres, db-mongo, cache-redis
related: partitioning-and-rebalancing, index-and-access-path-choice, load-balancing-strategy, hot-key-and-skew-mitigation
---
## When
Preconditions: Data is partitioned by a primary key and queries exist on at least one other attribute; you know their frequency and how many partitions exist. [own: intake, a judgement call of this card]
Scale: A query that fans out to all partitions costs N calls, with tail latency set by the slowest of N; keep fan-out under about 10 partitions for interactive paths. [own: planning threshold, a judgement call of this card]
## Choose
- Local indexes (each partition indexes its own data): cheap writes, reads must scatter to all partitions. Use for rare or batch queries. [own: tradeoff rule, a judgement call of this card] [tools: db-mongo]
- Global indexes (partitioned by the indexed value): single-partition reads, writes touch a second partition, so update asynchronously and accept lag. [own: tradeoff rule, a judgement call of this card]
- Maintain a lookup table (value to primary key) in a separate keyspace for hot secondary lookups, written in the same transaction if one node holds both. [own: manual global index, a judgement call of this card] [tools: db-postgres]
- Choose the partition key so that the most frequent query is single-partition; denormalise a copy per access path if needed. [own: query-first key design, a judgement call of this card] [tools: db-postgres]
- Routing: clients ask a routing tier or hold a cached shard map, refreshed on a version mismatch error. [own: routing design, a judgement call of this card] [tools: cache-redis]
- Use consistent hashing or a fixed number of virtual shards (at least 10 per node) so a node change moves only 1 over N of keys. [cite: paper:consistent-hashing-random-trees]
## Avoid
- Scatter queries on the user-facing hot path. [own: tail latency, a judgement call of this card]
- Synchronous cross-partition index updates in one request. [own: availability, a judgement call of this card]
- A static shard map hard coded in clients. [own: rolling change, a judgement call of this card]
## Trade-offs
Local indexes shift cost to reads, global indexes to writes and lag. Reverse a global index when index lag exceeds user staleness tolerance.
## Failure modes
- Index lags behind data. Detect with a count of rows missing from the index in a sampled check.
- Stale routing sends writes to the wrong shard. Detect with misroute error counter.
- Scatter query tail latency. Detect with p99 fan-out time against p50.
## Alternatives
- Single node with ordinary secondary indexes, built with db-postgres.
- Sharded document store, built with db-mongo.
- Cached lookup keyed by attribute, built with cache-redis.
