---
id: cache-effectiveness-and-when-not-to-cache
cite: paper:metastable-failures-distributed-systems
evidence: moderate
thresholds: derived
decision: which numbers show a cache earns its place (beyond hit ratio) and which read paths should not be cached at all
tools: cache-redis, cache-memcached
related: cache-sizing-and-admission, cache-aside-and-invalidation, cache-outage-fail-open-and-warmup, cache-replacement-policy-choice, hot-key-and-skew-mitigation
---
## When
Preconditions: A cache already runs, or is proposed, on a read path whose request rate, origin latency, value sizes and write rate you can read from metrics or logs. [own: every figure below comes from those counters]
Scale: Judge a cache per key class once a class carries more than 1000 reads per second or more than 10 percent of cache memory. [own: both figures are assumed attention thresholds]
## Choose
- Report hit ratio per key class, and report it twice: per request and per byte. [own: a few large values can hold most bytes while many small ones hold most requests]
- Measure the miss penalty (origin time plus fill cost) and judge the cache by time saved: mean latency = hit x t_hit + (1 - hit) x t_miss, so at 0.5 ms hit, 40 ms miss, 90 percent hits the mean is 4.45 ms and at 80 percent it is 8.4 ms. [own: 0.9 x 0.5 + 0.1 x 40 = 4.45 and 0.8 x 0.5 + 0.2 x 40 = 8.4]
- Report the origin load at an empty cache (rate x cold miss ratio) beside the hit ratio; when it exceeds origin capacity the cache is a hard dependency, see cache-outage-fail-open-and-warmup. [cite: paper:metastable-failures-distributed-systems]
- Track the age of evicted entries: when they are evicted younger than their TTL, memory and not the TTL is deciding what stays, and sizing or the replacement policy is the lever. [own: eviction age below TTL means the budget is not what the cache honours]
- Measure staleness by sampling: compare a sample of cached values with the origin and report the age at disagreement against the staleness budget. [own: a lost invalidation is invisible to hit ratio]
- Do not cache a path when any of these holds: each key is read about once per TTL, the origin answer is as fast as the cache hop, the read must see the caller's own write and no consistency token exists, or the answer depends on a permission that changes faster than the TTL. [own: each case yields misses, or wrong answers, at the cost of a second system]
## Avoid
- Alerting on one global hit ratio: a hot class can hide a class that never hits, and a large class can hide a small one. [own: the shipped CacheHitRatioLow alert is global] [tools: cache-redis]
- Reading a high hit ratio as proof the cache is worth its cost: compare origin requests avoided per second with the cache's cost and added staleness. [own: a ratio says nothing about absolute load removed]
- Caching under near-uniform access when the cache holds a small fraction of the data: the expected hit ratio is about the fraction cached. [own: with uniform reads each entry is equally likely, so a 10 percent cache hits about 10 percent]
## Trade-offs
Per-class and per-byte metrics cost label cardinality and a thin client wrapper; the shipped server metrics are global, so classes need client-side counters. Reverse a decision not to cache when a profile later shows the origin is the bottleneck and the key classes pass the conditions above. [own: re-test the conditions rather than the habit]

Reversal trigger: Cache a path previously refused when its origin cost exceeds 50 ms at p95 and its repeat-read share passes 30% in a replayed day of traffic. [own: 50 ms of origin cost is where a hit visibly saves a user time]

## Failure modes
- Hit ratio is healthy while one class is cold or error-filled: detect with hit ratio and error ratio per key class, not only globally.
- Evictions begin to rise while TTLs are unchanged: detect with eviction rate against memory used and the age of evicted entries.
- Origin load jumps on a cache restart or failover: detect with origin requests per second against the cache's restart time in a rollout.
## Alternatives
- cache-redis server metrics and its alerts (evictions, hit ratio, memory near max): wins as the global floor, with per-class counters added in the client.
- cache-memcached server counters and alerts: wins for the same floor on a memcached fleet.
- Read replicas, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): win when the path fails the not-to-cache conditions and the origin needs relief.
