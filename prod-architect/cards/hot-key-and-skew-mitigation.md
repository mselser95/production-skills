---
id: hot-key-and-skew-mitigation
cite: paper:dynamo
evidence: moderate
thresholds: derived
decision: how to handle a key or partition that receives disproportionate load
tools: cache-patterns, cache-redis, db-postgres
related: partitioning-and-rebalancing, cache-aside-and-invalidation, load-balancing-strategy, rate-limiting-and-admission-control, lsm-compaction-strategy-choice, parallel-scan-work-distribution, sampled-load-choice-and-stale-signal, shard-assignment-function, sharded-secondary-indexes-and-routing, auto-sharding-service, per-tenant-capacity-and-admission, read-repair-and-anti-entropy-cadence, shard-key-choice-by-access-pattern, partition-count-and-size-targets, batch-join-and-skew-strategy, consumer-parallelism-and-partition-count, stream-partition-key-and-ordering-scope, coordination-free-lattice-store, read-from-any-chain-replica, stampede-protection-choice, cache-effectiveness-and-when-not-to-cache, key-value-table-key-design
---
## When
Preconditions: You have per-partition request and byte counters and can name the top keys by traffic. [own: skew cannot be treated without seeing it]
Scale: A key is hot when its rate r exceeds one partition's capacity c at your target utilisation u, that is r > u x c; then the partition cannot serve it however many nodes you add. [own: definition from capacity, c and u measured by you] Numeric bar: utilisation target u of 70% of capacity c. [own: seventy percent keeps a burst from saturating the partition]
## Choose
- Hot reads: cache with a short time to live and request coalescing so one miss triggers one origin load. [own: cuts origin load to one request per expiry] [tools: cache-redis]
- Hot writes: split the key into N sub-keys with N = ceil(r / (u x c)) and combine on read; reads then cost N lookups. [own: N sub-keys share r evenly if the suffix is random] [tools: db-postgres]
- Counters: buffer increments in memory and flush on an interval; the loss window on a crash equals that interval. [own: batching trades loss window for write rate] [tools: cache-redis]
- Isolate known heavy tenants on their own partitions. [own: bounds their effect on others]
- Rate limit or shed the heaviest callers before the hot partition saturates. [own: admission control protects shared capacity]
- If load is range skewed, split the hot range; stores that partition by key range do this by splitting a tablet on size or load, while hashing alone does not help a single hot key. [cite: paper:bigtable]
- Keep a small registry of which keys are split and add the random suffix only to those, since suffixing every key multiplies reads for no gain; readers consult the registry and fan out only for registered keys. [cite: ddia1:ch06] [tools: cache-patterns]
- Cap the size of a cached value and split larger ones into chunks under a manifest key, because one very large value blocks the cache's single-threaded command loop while it is read or deleted and concentrates network load on one node. [own: the cost of a read grows with its bytes and the engine serves commands one at a time] [tools: cache-redis]

## Avoid
- Adding nodes to relieve one hot key. [own: the key still maps to one partition]
- Sequential keys such as timestamps as the range-partition key for writes. [own: all new writes land on the last range]
## Trade-offs
Splitting a key costs N reads; caching costs staleness up to the time to live. Undo a split when the key's rate falls below u x c again, since the read fan-out is then pure cost.

Reversal trigger: Split or replicate a key when its rate exceeds 70% of one partition's capacity, which DynamoDB designs at 1,000 write units per second [cite: doc:dynamodb-partition-throughput §Best practices for partition keys]; remove the split when its traffic stays under 30% for a week. [own: assumed 70 percent leaves room for a 1.4x burst (100 over 70) before saturation, so 700 of 1,000 write units; load-test one partition to its knee and compare with the burst ratio in a week of per-key rate logs]

## Failure modes
- One partition saturates while others idle. Detect with the ratio of the busiest partition's load to the median.
- Cache stampede at expiry. Detect with origin request spikes aligned to the time to live.
- Split keys drift apart. Detect with periodic reconciliation of the sum.
## Alternatives
- Cache layer, built with cache-redis.
- Database with partitioned tables, built with db-postgres.
- Dedicated sharding middleware: none in tree.
- Suffix-sharded partition key on a managed key-value table, built with db-dynamodb: its unit states the rule as text (shard a key that must be hot with a suffix and fan the read out, because adaptive capacity does not rescue one hot key); nothing in the unit exercises a real hot partition, since the emulator ignores capacity, so the ceiling is a measurement to take in the service.
