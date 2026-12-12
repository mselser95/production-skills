---
id: cache-key-design-and-versioning
cite: paper:memcache-at-scale
evidence: moderate
thresholds: derived
decision: how an application cache key is composed (service, schema version, tenant, entity, id) so that deploys, tenants and key classes cannot collide, and how classes are separated
tools: cache-redis, cache-memcached
related: cache-aside-and-invalidation, edge-cache-keys-and-ttl-policy, two-tier-process-and-shared-cache, negative-caching-and-poisoning, per-user-and-authorization-caching, cache-invalidation-strategy-choice
---
## When
Preconditions: More than one service or more than one binary version reads the same cache, values are serialised objects whose shape changes with releases, and some key groups differ in churn or miss cost. [own: any one of the three breaks an unversioned flat key space]
Scale: Needed above 2 services or 2 simultaneously deployed versions on one cache, or above 10 million keys where one noisy class can evict the rest. [own: a rolling deploy always has two versions live]
## Choose
- Compose keys as service, schema version, entity and id, and tenant where there is one, in that order, for example the shape the shipped README shows with a version segment. [own: a stable prefix order allows prefix isolation and per-class metrics] [tools: cache-redis, cache-memcached]
- Bump the version segment whenever the serialised shape changes, so old and new binaries use different keys during a rolling deploy and nothing needs a flush. [own: a flush sends the full load to the origin] [tools: cache-redis]
- Put the tenant id inside the key and also inside the stored value, and compare them on read; a key bug must fail a check, not leak another tenant's data. [own: two independent copies of the id make a single mistake detectable]
- Separate key classes that differ in churn or miss cost into pools of their own, so a high-churn class with a cheap miss cannot evict an expensive-to-rebuild class. [cite: paper:memcache-at-scale]
- Bound key cardinality per class: a key that embeds a free-form field (search text, a timestamp to the second) at 1000 requests per second creates up to 1000 keys per second that are never read twice. [own: a key never asked twice can never be a hit]
## Avoid
- Reusing one key space between old and new schema versions with a version check on read only, since the old binary overwrites new values in a rolling deploy. [own: both versions write the same key]
- Raw user input in keys without length bounds and encoding, which allows collisions and oversized keys. [own: a separator character in the input can forge another key]
- A single global flush as the version-change mechanism. [own: a full flush is a cold start for every class]
## Trade-offs
Versioned keys leave the previous version's entries to expire by TTL, doubling cache memory for one TTL after each shape change. Pool separation lowers hit ratio on the shared remainder. Reverse the version segment only when the stored shape is guaranteed backward compatible for the whole rollout.

Reversal trigger: Stop bumping the version segment when the extra memory for one TTL exceeds 50% of cache size; roll the change in smaller key classes instead. [own: half the cache holding old versions halves the useful hit capacity]

## Failure modes
- Orphaned old-version entries hold memory: detect with memory by version label and evictions rising after a deploy.
- A key collision shows one tenant another's data: detect with the tenant-in-value mismatch counter, which must stay at zero.
- Cardinality grows: detect with distinct keys per class per hour against the budget.
## Alternatives
- cache-redis: the app role is limited to a key prefix by its ACL, so the prefix is also the isolation boundary.
- cache-memcached: one ring definition carries a key prefix that every client loads.
- none in tree: cross-class pools need separate instances or the memcached proxy.
