---
id: cache-invalidation-strategy-choice
cite: paper:memcache-at-scale
evidence: moderate
thresholds: derived
decision: which mechanism removes stale entries (expiry only, versioned keys, a delete driven by the commit log, or a lease-guarded fill) and the worst staleness each admits
tools: cache-memcached, cache-redis
related: cache-aside-and-invalidation, cache-consistency-at-scale, cache-key-design-and-versioning, two-tier-process-and-shared-cache, ttl-budget-and-jitter
---
## When
Preconditions: You know the staleness budget in seconds for each key class, how often each class is written, and whether the fill can read from a lagging replica. [own: each mechanism below bounds staleness by a different quantity]
Scale: Choose per key class once writes to cached rows exceed about 1 per second per key group or the budget is under 10 seconds. [own: both figures are assumed points where expiry alone stops fitting]
## Choose
- Expiry only: the worst staleness is the TTL plus the lag of the source the fill read; take it when the budget is at least that and writes are rare. [own: staleness = TTL + replica lag]
- For HTTP responses the freshness lifetime is the staleness contract: a stored response may be reused until its age exceeds the lifetime, so the lifetime is the number to set. [cite: paper:rfc9111]
- Versioned keys: put a version in the key, bump it on write, and let old entries age out; readers see the new data as soon as they read the version, at the price of one extra lookup per read and memory held by orphans until they expire. [own: staleness = age of the version lookup; see cache-key-design-and-versioning]
- Event-driven delete: derive the deletes from the database commit log rather than from the writer, so a delete is replayable and staleness equals the pipeline lag. [cite: paper:memcache-at-scale] [tools: cache-memcached]
- If the fill can read a replica that lags by L seconds, a delete at commit can be followed by a refill of the old row; fill from the primary for the key group, or repeat the delete after more than L seconds. [own: the delete can run before the replica has the write]
- Combine: an event-driven delete for the budget you promise and an expiry for the budget you survive, set to the larger staleness you can tolerate when the event path loses a message. [own: expiry backstops a lost message]
## Avoid
- Writing the new value into the cache from the writer instead of deleting it, because two writers can leave the older value cached. [cite: paper:memcache-at-scale]
- A routine whole-cache flush as the invalidation mechanism: the next minute sends the full miss rate to the origin; see cache-outage-fail-open-and-warmup. [own: a flush is a cold start on purpose]
## Trade-offs
Expiry is the cheapest and the loosest; versioned keys and event-driven deletes tighten staleness and add a moving part each; a lease adds a round trip on the miss path. Reverse toward expiry only when the measured staleness of the tighter mechanism is not what users noticed. [own: complexity must buy a staleness users see]

Reversal trigger: Fall back to expiry only when measured staleness from versioned keys or deletes exceeds the TTL by 2 times, or the invalidation stream lags over 5 s at p99. [own: staleness double the TTL means the tighter mechanisms add cost for no gain]

## Failure modes
- The event path stalls and stale entries persist: detect with the age of the newest processed log position against now, and a sampled cache-versus-origin compare.
- Orphaned versioned entries fill the cache: detect with memory used by old versions and the eviction rate.
- A refill after a delete restores an old row: detect with a sampled compare of values just after writes.
## Alternatives
- cache-memcached with leases: wins when the fill must reject a stale set and many languages share the ring.
- cache-redis with delete-after-commit and TTL: wins for a simpler stack and short budgets met by expiry.
- Read replicas, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): win when the staleness budget is below what any invalidation path can promise.
