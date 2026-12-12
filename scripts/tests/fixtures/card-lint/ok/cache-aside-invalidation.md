---
id: cache-aside-invalidation
cite: paper:memcache-at-scale
evidence: moderate
thresholds: derived
decision: how a cache stays consistent with its source of truth
tools: cache-memcached, cache-redis
related: replication-lag-reads
---
## When
Preconditions: The read to write ratio is above 20 to 1 and readers tolerate a staleness budget of 30 seconds. [own: above 20 to 1 each refill is amortised over 20 hits, below it the cache adds a hop for little gain]
Scale: Pays off above 10000 reads per second per key group, with a target hit ratio of 95 percent. [own: assuming a 5 ms refill and 20 hits per refill, a 95 percent hit ratio saves 19 of 20 origin calls]
## Choose
- Delete the cached key on write and let the next read refill it. [cite: paper:memcache-at-scale] [tools: cache-memcached]
- Give every key a TTL of 30 seconds so a lost delete heals itself. [cite: paper:memcache-at-scale] [tools: cache-memcached] [own: 30 seconds mirrors the staleness budget we assume]
- Throttle refills to one in flight per key, with a lease of 10 seconds. [cite: paper:memcache-at-scale] [tools: cache-redis] [own: the lease length is our heuristic, tune per refill cost]
```yaml
cache:
  ttl_s: 30
  refill_lease_s: 10
  max_inflight_refills_per_key: 1
```
## Avoid
- Writing the new value into the cache from two concurrent writers. [cite: paper:memcache-at-scale]
- Setting no TTL on keys that a delete can miss. [cite: paper:memcache-at-scale]
## Trade-offs
A delete-based scheme costs one extra database read per write and avoids the race of two writers storing different values.
Reversal trigger: Remove the cache when the hit ratio stays under 80 percent for a week, and scale the database path instead. [cite: paper:memcache-at-scale]
## Failure modes
- A delete lost between the commit and the cache leaves stale data up to the TTL. Detect it with the stale-read canary above the 30 second budget.
- A hot key expires and a herd hits the database. Detect it with database read QPS above 5 times baseline right after an expiry.
## Alternatives
- Write-through caching, built with cache-redis: wins when writes are under 1 per second per key and a stale read is never acceptable.
- Read replicas, built with db-postgres: win when the read to write ratio is below 20 to 1 and the query is already cheap.
- Materialized view, built with db-postgres: wins when one expensive aggregate is read more than 100 times per refresh and a 5 minute staleness is fine.
- Cache-aside (chosen), built with cache-memcached: wins above 20 to 1 with a 30 second budget and many distinct keys, where a view cannot cover the key space.
