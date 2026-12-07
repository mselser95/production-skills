---
id: hot-key-and-skew-mitigation
cite: paper:dynamo
evidence: moderate
thresholds: derived
decision: how to handle a key or partition that receives disproportionate load
tools: cache-redis, db-postgres
related: partitioning-and-rebalancing, cache-aside-and-invalidation, load-balancing-strategy, rate-limiting-and-admission-control
---
## When
Preconditions: You have per-partition request and byte counters and can name the top 10 keys by traffic. [own: observability precondition, a judgement call of this card]
Scale: Act when one partition carries more than 3 times the median partition load, or one key exceeds 5% of the whole workload. [own: planning thresholds, a judgement call of this card]
## Choose
- Read hot keys: cache with a short time to live and request coalescing so one miss triggers one load. [own: protect origin, a judgement call of this card] [tools: cache-redis]
- Write hot keys: split the key into N sub-keys (suffix 0 to N-1) and combine on read; pick N near 10 times the overload factor. [own: key splitting heuristic, a judgement call of this card] [tools: db-postgres]
- Counters: buffer increments in memory and flush each second. [own: batching rule, a judgement call of this card] [tools: cache-redis]
- Isolate known heavy tenants onto their own partitions. [own: isolation rule, a judgement call of this card]
- Shed or rate limit the heaviest callers before the hot partition saturates. [own: admission rule, a judgement call of this card]
- Rebalance by splitting the hot range when load is range skewed; hashing alone does not fix a single hot key. [cite: paper:dynamo]
## Avoid
- Adding nodes for a single hot key. [own: wrong lever, a judgement call of this card]
- Sequential keys (timestamps) as a range partition key for writes. [own: tail hotspot, a judgement call of this card]
## Trade-offs
Splitting a key costs read fan-out of N; caching costs staleness. Reverse key splitting when the key cools below the threshold for a week.
## Failure modes
- One partition saturates while others idle. Detect with per-partition CPU and request spread ratio.
- Cache stampede on expiry. Detect with origin request spikes aligned to the time to live.
- Split keys drift out of sync. Detect with periodic reconciliation of the sum.
## Alternatives
- Cache layer, built with cache-redis.
- Database with partitioned tables, built with db-postgres.
- Dedicated sharding middleware: none in tree.
