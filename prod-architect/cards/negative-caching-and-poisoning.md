---
id: negative-caching-and-poisoning
cite: paper:rfc9111
evidence: moderate
thresholds: derived
decision: whether to cache a not-found or error answer, for how long, and how to keep a cached absence from hiding data that was just created
tools: cache-patterns, cache-redis
related: cache-consistency-at-scale, ttl-budget-and-jitter, cache-key-design-and-versioning
---
## When
Preconditions: Lookups of keys that do not exist are a measurable share of reads (miss ratio on absent keys), and creates of the same keys happen within seconds of lookups (sign-up, then read). [own: negative caching only pays when absent keys are asked for repeatedly]
Scale: Consider it when more than 5 percent of origin reads return not-found, or when one scanner can send over 1000 distinct absent keys per second. [own: both figures are assumed thresholds for origin cost and attack volume]
## Choose
- Cache a confirmed not-found with a TTL much shorter than that of a hit, 30 to 60 s as the shipped README suggests, and always shorter than the time a user waits after creating the object. [own: the cap on a wrong absence equals the negative TTL] [tools: cache-redis, cache-patterns]
- Make a create delete the negative entry for its key after commit, the same rule as for updates, so only a lost delete is bounded by the short TTL. [own: create is a write and must invalidate] [tools: cache-patterns]
- Store the marker as a distinct sentinel value and never as an empty value, so a null result and a real empty record cannot be confused and a reader cannot treat absence as data. [own: an empty string stored as a hit would be returned as a valid object] [tools: cache-patterns]
- Cache only definitive absences (not-found from the source of truth); never cache a timeout, a 5xx or a read from a replica that has not caught up. [own: a timeout or 5xx says nothing about whether the data exists]
- Against key-guessing floods, put a compact membership check in front instead of storing a sentinel per guessed key, so cache memory is not driven by the attacker. [own: 1000 absent keys per second x 60 s x 100 bytes = 6 MB per minute of junk]
## Avoid
- Negative entries on a path that reads a lagging replica, since the absence may be only lag and then it is stored as truth. [own: lag of 2 s with a 60 s negative TTL stretches one stale read to a minute]
- The same TTL for negative and positive entries. [own: the cost of a wrong absence is a missing record, worse than an old value]
- Caching a permission-denied or error for a shared key, because it then answers every user. [cite: paper:rfc9111]
## Trade-offs
Negative caching lowers origin reads for absent keys and adds a window in which a new object looks missing. Reverse it for a key class where creation is followed by an immediate read and no consistency token exists; use the token instead (cache-consistency-at-scale).

Reversal trigger: Shorten the negative TTL to under 5 s when creates follow misses within 1 minute for over 1% of keys; cache absences only when the miss rate exceeds 20%. [own: 5 s is shorter than the create-after-miss gap for typical users]

## Failure modes
- A new object is invisible for the negative TTL: detect with support reports and a canary that creates and reads a key.
- Junk keys fill memory: detect with negative entries as a share of keys above 20 percent and with evictions.
- A replica-lag absence is cached: detect with negative hits whose key exists in the primary on sampled recheck.
## Alternatives
- cache-redis: holds sentinels with TTL; its README sets the 30 to 60 s guidance.
- Membership filter in process, none in tree: wins against guessing floods with a very large key space.
