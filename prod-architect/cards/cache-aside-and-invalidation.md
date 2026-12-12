---
id: cache-aside-and-invalidation
cite: paper:memcache-at-scale
evidence: moderate
thresholds: derived
decision: whether to cache a read path at all, and how the cache stays consistent with the database
tools: cache-memcached, cache-patterns, cache-redis
related: cache-sizing-and-admission, backpressure-and-overload, authorization-model-choice, cache-consistency-at-scale, graph-and-relationship-queries, hot-key-and-skew-mitigation, edge-cache-keys-and-ttl-policy, stale-while-revalidate-and-origin-shield, stampede-protection-choice, write-path-cache-pattern-choice, two-tier-process-and-shared-cache, ttl-budget-and-jitter, cache-key-design-and-versioning, cache-outage-fail-open-and-warmup, cache-effectiveness-and-when-not-to-cache, cache-invalidation-strategy-choice
---
## When
Preconditions: Measured read to write ratio on the key group is above 20 to 1, the database is the read bottleneck (p99 or CPU), and readers tolerate a stated staleness budget in seconds. [own: the 20 to 1 ratio and the budget are planning heuristics]
Scale: Consider a cache above 5000 reads per second on one key group, or when one database read costs more than 5 ms at p99. [own: both figures are planning heuristics, not from a source]
## Choose
- Cache nothing until a profile shows the database read path is the bottleneck; first fix the query or add a replica. [own: a cache adds a consistency problem, so it must earn its place]
- Use cache-aside: the reader checks the cache, on a miss reads the database and fills; the writer commits to the database, then deletes the key rather than writing a new value. [cite: paper:memcache-at-scale] [tools: cache-memcached, cache-redis, cache-patterns]
- Put a TTL on every key so a lost delete heals itself within the staleness budget. [own: the sources do not prescribe it; it bounds the damage of a missed invalidation] [tools: cache-redis]
- Drive the deletes from the database commit log rather than from the writer, so a lost delete can be replayed. [cite: paper:memcache-at-scale] [tools: cache-memcached]
- Use a lease on each miss: it stops a herd, and it also rejects a stale set, where a reader fills an old value after the writer already deleted the key. [cite: paper:memcache-at-scale] [tools: cache-redis, cache-patterns]
- Where the cache holds graph-like objects, route every write through the one layer that owns the cache so it can invalidate precisely. [cite: paper:tao]
```yaml
cache:
  ttl_s: 60
  refill_lease_s: 5
  max_inflight_refills_per_key: 1
  on_write: delete
```
## Avoid
- Updating the cached value from the writer path, since two racing writers can leave the older value in the cache. [cite: paper:memcache-at-scale]
- Filling the cache from a reader with no lease or version check, since a slow reader can store an old value after the delete. [cite: paper:memcache-at-scale]
- Keys with no TTL when invalidation travels over an asynchronous path that can drop messages. [own: a lost delete is only bounded by a TTL, which the sources do not prescribe]
- Letting every application server talk to the cache with its own invalidation logic. [cite: paper:tao]
## Trade-offs
Reverse when the hit ratio stays low or invalidation bugs cost more than the saved database load: remove the cache and scale the database path instead. [own: a cache that does not pay for itself is pure risk]
Delete-on-write costs one extra database read after each write but removes the write-write race. Leases trade a little read latency on a hot miss for protection of the database. A cache in front of a replica set can serve data older than the replica lag, so the budget must include the lag.

Reversal trigger: Remove the cache when the hit ratio stays under 80% for a week or invalidation bugs cause more than 1 stale-read incident per quarter, and scale the database path instead. [own: assumed break-even where hit ratio times saved read time stops exceeding the added hop; check it by timing the hop and the database read separately]

## Failure modes
- A delete is lost between commit and cache: stale reads persist until TTL. Detect with a canary that compares cache and database for sampled keys and alerts when disagreement outlives the budget.
- A hot key expires and a herd hits the database. Detect with database read QPS spiking right after expiry, and with a miss ratio per key.
- A cold or restarted cache sends all traffic to the database. Detect with hit ratio dropping below its baseline; warm it or shed load before it overloads the database.
## Alternatives
- Read replicas, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): win when the ratio is below 20 to 1 or replica lag fits the staleness budget.
- Write-through into cache-redis: wins when writes are rare per key and a stale read is rarely acceptable, though the database and cache writes are not atomic so staleness remains possible, at the cost of coupling writers to the cache.
- Materialized view, built with db-postgres: wins when one expensive aggregate is read often and the budget is minutes.
- Cache-aside (chosen), built with cache-memcached: wins when the key space is large and the staleness budget is seconds.
