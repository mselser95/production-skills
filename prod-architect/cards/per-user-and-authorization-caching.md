---
id: per-user-and-authorization-caching
cite: paper:zanzibar
evidence: moderate
thresholds: derived
decision: whether and where per-user data and authorization decisions may be cached, under which key and for how long, without showing one user another's data or honouring a revoked right
tools: cache-patterns
related: authorization-model-choice, edge-cache-keys-and-ttl-policy, cache-key-design-and-versioning, cache-consistency-at-scale, read-through-and-refresh-ahead-choice
---
## When
Preconditions: A permission check costs more than a few milliseconds (a graph walk or a remote call), runs on most requests, and you have a revocation budget: how long a removed user may keep access. [own: the budget is a product rule, not an engineering one]
Scale: Consider a decision cache when checks exceed 1000 per second or one check costs over 5 ms and the same subject-resource pair repeats within a minute. [own: both figures are assumed thresholds]
## Choose
- Where the response itself is per user, it must vary on the request header that identifies the user (or be private), otherwise a shared cache serves one user's response to another; the header and storage rules are in edge-cache-keys-and-ttl-policy. [own: a shared cache keys on the URL unless told otherwise]
- For revocations that must take effect at once, delete the affected decision keys from the revocation path. [own: a TTL alone delays the effect by up to its full length]
- Key a decision on subject, action, resource and policy version, and bump the policy version when roles or relations change, so a cached allow cannot outlive the rule that produced it. [own: a version in the key makes a policy edit a mass invalidation without a flush]
- Set the decision TTL at or below the revocation budget, minus the replication lag of the permission store: 60 s budget and 5 s lag gives 55 s at most. [own: 60 - 5 = 55 s]
- Cap cached allows at the revocation budget and cache denies for less, about 5 s, only so that a fresh grant takes effect quickly; a deny kept for the full budget would make new users wait while a long allow is the actual security exposure. [own: the two errors differ in cost, so 5 s for denies against 55 s for allows]
- Store with every cached decision the permission-store snapshot or consistency token it was computed at, and refuse to reuse it for content written after that point, so a removed user cannot be shown newer content by an older decision. [cite: paper:zanzibar]
- Cache per-user data in the per-user key space, with the user id in the key and in the stored value so the two are compared on read. [own: a mismatch between key and value is a detectable bug]
## Avoid
- A shared key for any page that embeds the user's name or tenant. [own: the key then cannot tell two users apart]
- Reusing a cached decision, whatever its age, for content that was written after the decision was computed. [cite: paper:zanzibar]
## Trade-offs
A decision cache cuts check latency and load and adds a window of wrong answers equal to its TTL; no cache gives exact answers at the cost of every check. Reverse (shorten the TTL or remove the cache) when a revocation audit finds access after the budget.

Reversal trigger: Shorten an authorization cache TTL to under 60 s when revokes must apply faster, and skip the cache when the check costs under 5 ms. [own: 60 s is the usual revoke-latency promise]

## Failure modes
- A removed user keeps access: detect with a canary that revokes a test grant and reads until denied, alerting when it exceeds the budget.
- One user sees another's page: detect with response bodies whose embedded user id differs from the authenticated one.
- A policy change leaves old allows: detect with decisions served whose policy version is not the current one.
## Alternatives
- none in tree: the permission store itself is chosen in authorization-model-choice; db-postgres holds relation tuples in that card.
- Shared-cache copies built with cache-redis under the contracts of cache-patterns (its HTTP contract covers what a shared cache may store, Vary and validation): wins for data that is the same for every user of a key; neither module ships an authorization-aware key, so the user or tenant component of the key is yours to add and to test, and a per-user answer must never be stored under a key without it.
