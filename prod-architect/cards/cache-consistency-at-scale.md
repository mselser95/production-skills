---
id: cache-consistency-at-scale
cite: paper:flighttracker
evidence: moderate
thresholds: derived
decision: how a cache in front of a replicated store bounds staleness and still gives a user their own writes
tools: cache-redis, cache-memcached, db-postgres, cache-patterns
related: cache-aside-and-invalidation, leader-follower-read-consistency, consistency-model-choice, tail-latency-and-fanout, read-your-writes-over-derived-views, edge-cache-keys-and-ttl-policy, stale-while-revalidate-and-origin-shield, write-path-cache-pattern-choice, two-tier-process-and-shared-cache, negative-caching-and-poisoning, per-user-and-authorization-caching, cache-invalidation-strategy-choice
---
## When
Preconditions: Reads go through a cache and replicas, writes go to one primary, users must see their own recent writes, and you have a staleness budget in seconds for everyone else and a measured replica lag. [own: the budget and the lag decide which reads need a token]
Scale: Needed when the replica lag or the cache refill time exceeds the time a user takes to act on what they just wrote (often a page reload, a few seconds), which is common once replicas sit in another region. [own: planning condition tied to user behaviour] Numeric bar: replica lag p99 above 1 s. [own: a page reload takes about a second for most users]
## Choose
- Give each user a small record of their recent writes (a consistency token), updated on every write they make; a read is served from a cache or replica only if that source has already applied those writes, else it goes to a fresher source. [cite: paper:flighttracker]
- Keep the token short-lived and bounded: it only has to cover the replication and invalidation delay, then it expires. [own: the token is needed only until all copies have caught up]
- For the single-region basics (delete after commit, leases, TTL) apply cache-aside-and-invalidation; this card adds only what changes at scale. [own: pointer to the committed card, not restated]
- Across regions, replicate invalidations from each region's own commit log, and let a write mark its key as recently written so reads in a remote region go to the primary until the replica catches up. [cite: paper:memcache-at-scale] [tools: cache-memcached]
- Store a version (a row version or log position) with each cached value and refuse to overwrite a higher version with a lower one. [own: a monotonic version makes late fills harmless] [tools: cache-redis]
- Cache a not-found result too, with a short expiry shorter than the staleness budget, and invalidate it on create. [own: absence reads repeat just as often as hits]
- Let one layer own each cached object, so a single owner serialises its updates and its invalidations. [cite: paper:tao]
```sql
-- token = log position returned to the client after its write
SELECT pg_current_wal_lsn();
-- run on the replica the fill read from
SELECT pg_last_wal_replay_lsn() >= '0/16B3748'::pg_lsn;
```
## Avoid
- Writing the new value into the cache from the writer at the same time as the database write: two writers race and the older can win. [own: concurrent set and delete have no order]
- A token that grows without bound or is checked against every replica on every read; keep it per user and expire it. [own: unbounded tokens cost more than the staleness they prevent]
- Using one global leader read for everyone to be safe; which reads need the leader is decided in leader-follower-read-consistency. [own: pointer to the committed card, not restated]
## Trade-offs
The token buys read-your-writes for the writer only; other users still see data up to the staleness budget. You pay with a per-user state store, a position check on the read path and a fallback read that costs more. The token above is a log position; a cache entry carries the position it was filled at, and the read compares the two. Reverse to plain TTL-bounded cache-aside when no user needs to see their own write within the staleness budget, or when every read already goes to the primary. [own: reverse conditions from the read pattern]

Reversal trigger: Drop the per-user position token when replica lag p99 stays under 200 ms, since staleness then falls below a page reload; add it back above 1 s. [own: assumed a page reload takes about 200 ms to notice and repeat, which masks smaller lag; reads that miss their own write at p99 lag show if that holds]

## Failure modes
- Lost invalidation leaves a stale key until expiry. Detect with a periodic sampled comparison of cache against the database and the invalidation lag in seconds.
- Stale fill after a delete. Detect with fill rejections from the version check; a drop to zero while writes continue means the check is off.
- Token store unavailable. Detect with token lookup errors; decide per read class whether to fail to the primary or to serve stale.
- Replica lag grows beyond the token lifetime. Detect with replica lag against token expiry; a user then sees old data after the token has gone.
## Alternatives
- Per-user token with a cache layer, built with cache-redis: wins when the token store and versioned values need atomic server-side updates.
- Lease-based cache invalidated from the commit log, built with cache-memcached: wins when the read load is high and the cache is a simple key-value store.
- Replica position checks, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): wins when the replica itself is the read source and no separate cache is used.
- Invalidation contracts with vectors, from cache-patterns (delete-on-write with the stale-set race, two tiers with invalidation fan-out, in-process cache bounds): wins when the argument is which interleaving may leave a stale value and how long; the vectors model concurrency with scripted yield points, so a real network race is not exercised.
