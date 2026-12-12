---
id: sharded-secondary-indexes-and-routing
cite: paper:cassandra
evidence: moderate
thresholds: derived
decision: how queries on non-key attributes are served in a partitioned store, and how requests find their shard
tools: db-postgres
related: partitioning-and-rebalancing, index-and-access-path-choice, load-balancing-strategy, hot-key-and-skew-mitigation, interleaved-hierarchical-schema, shard-key-choice-by-access-pattern, global-limits-and-aggregates-across-shards
---
## When
Preconditions: Data is partitioned by a primary key, queries exist on another attribute, and you know their rate and the partition count N. [own: N and the query rate set the cost of scattering]
Scale: A scatter query waits for the slowest of N shards: if each is slow with probability p, the chance at least one is slow is 1 - (1-p)^N, so p = 0.5% with N = 20 gives 1 - 0.995^20, about 9.5%, and N = 60 gives about 26%. [own: probability arithmetic that assumes shards are independent]
## Choose
- Local indexes (each partition indexes its own rows): cheap writes, but reads must scatter to all N partitions. Use for rare or batch queries. [own: the write cost stays on one shard] [tools: db-mongo]
- Global indexes (partitioned by the indexed value): reads touch one partition and writes touch a second one. Update them asynchronously and accept lag, or transactionally (several distributed SQL stores do) and pay an atomic commit across two partitions on every write (see distributed-commit-protocols). [own: the cost moves from reads to writes either as lag or as commit latency]
- Keep a lookup table (value to primary key) in its own keyspace for hot secondary lookups, written in one transaction when a single node holds both. [own: a hand-built global index kept in a table] [tools: db-postgres]
- Choose the partition key so the most frequent query is single-partition, and keep a denormalised copy per access path if needed. [own: the key is chosen from the dominant query] [tools: db-postgres]
- Route through a routing tier or a cached shard map refreshed when a shard answers with a version mismatch. [own: a mismatch error is a free signal that the map is stale]
- Use consistent hashing or a fixed pool of virtual shards: adding the Nth node then moves about 1/N of keys, and many virtual shards per node make the moved unit small. [cite: paper:consistent-hashing-random-trees]
- Keep one source of truth for the partition-to-node assignment, either in a coordination service that the routing tier subscribes to or spread by gossip with any node forwarding; node addresses change slowly enough that DNS is enough. [cite: ddia1:ch06]

## Avoid
- Scatter queries on the user-facing hot path. [own: tail latency per the Scale-line formula]
- Synchronous cross-partition index updates inside one request, unless the store commits them atomically (then accept that latency, see distributed-commit-protocols); a hand-made two-step update can leave index and data different after a crash. [own: without atomic commit a crash between the two writes leaves them inconsistent]
- A shard map hard coded in clients. [own: every rebalance would need a client release]
## Trade-offs
Local indexes shift cost to reads, global ones to writes and lag. Reverse a global index when its lag exceeds the staleness users accept; reverse a local one when scatter p99 misses the budget.

Reversal trigger: Use a global index when over 30% of queries filter by the secondary attribute and scatter across over 8 shards; local indexes are fine below that. [own: eight shards scattered make tail latency of the slowest dominate]

## Failure modes
- Index lags behind data. Detect with a count of rows missing from the index in a sampled check.
- Stale routing sends writes to the wrong shard. Detect with a misroute error counter.
- Scatter tail latency. Detect with p99 of fan-out time against p50.
## Alternatives
- Single node with ordinary secondary indexes, built with db-postgres.
- Cached lookup keyed by attribute, built with cache-redis.
- Sharded stores with native secondary indexes: none in tree (the document-store module runs one replica set).
