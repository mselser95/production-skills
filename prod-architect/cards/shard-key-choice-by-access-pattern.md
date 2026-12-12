---
id: shard-key-choice-by-access-pattern
cite: paper:bigtable
evidence: moderate
thresholds: derived
decision: which attribute (or composite) becomes the shard key, given ordered scans, hot writes and cardinality
tools: db-cassandra, db-dynamodb
related: shard-assignment-function, hot-key-and-skew-mitigation, partitioning-and-rebalancing, sharded-secondary-indexes-and-routing, auto-sharding-service, global-limits-and-aggregates-across-shards, partition-count-and-size-targets, key-value-table-key-design
---
## When
Preconditions: You have the top queries with their frequency, which of them need a range scan versus a point lookup, and the count of distinct values of each candidate key. [own: cardinality and query shape drive the choice]
Scale: A key with 1000 distinct values over 50 shards gives on average 20 values per shard, and a few large values dominate; below 10 values per shard expect visible skew. [own: 1000 / 50 = 20 values per shard]
## Choose
- Pick the attribute that appears in the equality predicate of the most frequent and most latency-sensitive queries, so each such query reaches one shard. [own: single-shard queries avoid fan-out latency]
- Use ordered key ranges when range scans on the key are common, since neighbouring keys live in one tablet and a scan reads few of them. [cite: paper:bigtable]
- Never lead a key with a value that grows over time (timestamp, sequence) in an ordered scheme, because every new write lands on the last range; put a bucket or the entity id in front. [own: monotonic keys concentrate inserts on the last range, a general property of range sharding]
- Use a composite key: partition by the entity so one entity's rows stay together, order within it by time for scans. [own: entity locality keeps the common read on one shard]
- Choose a key with at least 100 times more distinct values than shards so that load can be spread and moved in small pieces. [own: planning ratio so no value outweighs a shard]
- Treat the key as effectively fixed: some stores (MongoDB from about 4.2 allows updating shard-key values and from about 5.0 allows resharding, verify per version) can change it, but a changed key moves rows between shards and is a data move. [own: version dates are hedged and a key change always costs a migration]
## Avoid
- A low-cardinality key such as a status or a country as the only shard key. [own: few values cannot spread across many shards]
- Choosing a key by what is easy to generate rather than by the queries. [own: the query mix is the real constraint]
## Trade-offs
A key good for one query is poor for another; the secondary-index card covers the rest. Reverse the key when one shard exceeds twice the median load for a sustained week, or when most queries become scatter-gather; changing it is a full data move, so plan the migration as a rebalancing project.

Reversal trigger: Re-key when the busiest shard takes over 2 times the mean load for a day or over 30% of queries touch all shards. [own: twice the mean for a day shows a structural skew]

## Failure modes
- One hot shard. Detect with per-shard request rate and p99 against the median.
- Queries fanning to all shards. Detect with shards touched per query and alert on a rising median.
- Jumbo, unsplittable values. Detect with the largest key's size against the split threshold.
## Alternatives
- Hash-partitioned keys as in db-cassandra, which spread writes and give up range scans on the key.
- Application-level routing in service-go with an explicit directory; see shard-assignment-function.
- Partition key of a managed key-value table, built with db-dynamodb: wins when every access pattern is known up front and each is one key condition; its unit's rule is a high-cardinality partition key with no date, status or counter in it, because a hot partition cannot be fixed by capacity. The per-partition ceilings it quotes (about 3000 read and 1000 write units per second) come from vendor documentation and are not re-verified, and the emulator it tests on enforces no capacity at all.
