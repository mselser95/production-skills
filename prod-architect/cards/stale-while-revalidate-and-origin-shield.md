---
id: stale-while-revalidate-and-origin-shield
cite: paper:rfc5861
evidence: moderate
thresholds: derived
decision: whether an expired cache entry is served stale while it refreshes in the background, and whether edge caches fetch through one shield tier to protect the origin
tools: cache-patterns, cache-redis
related: edge-cache-keys-and-ttl-policy, cache-consistency-at-scale, cache-aside-and-invalidation, backpressure-and-overload, stampede-protection-choice, ttl-budget-and-jitter, conditional-requests-and-targeted-purge, read-through-and-refresh-ahead-choice
---
## When
Preconditions: Brief staleness is acceptable for the content class (a stated bound in seconds), and an origin fetch is slow or costly enough that waiting users and simultaneous refreshes matter. [own: staleness bound must come from the product, not the cache]
Scale: A popular object expiring with more than 100 concurrent requests per second, or edge locations above 20 each fetching from the origin. [own: each edge refetch multiplies origin load by the edge count]
## Choose
- Allow stale service for a bounded window after expiry with the stale-while-revalidate directive, and use stale-if-error where an origin outage should serve old content instead of an error. [cite: paper:rfc5861] [tools: cache-patterns]
- Collapse concurrent misses for one key into a single origin request at each cache tier (request coalescing); the others wait for it or get the stale copy. [own: without coalescing a miss storm equals the request rate] [tools: cache-patterns]
- Put one shield tier between edges and the origin so a miss in any edge becomes at most one origin fetch per region. [own: origin fetches scale with shields, not with edges]
- Add jitter to lifetimes of objects created together so they do not all expire in the same second. [own: synchronised expiry produces a periodic miss storm] [tools: cache-patterns]
- Choose the freshness lifetime and the stale window together so that their sum, plus a typical origin fetch time, stays within the product's staleness bound; the worst age a user sees is the lifetime plus the stale window plus the revalidation fetch time. [own: age is lifetime plus window plus fetch time]
- Compute the age of a stored response, and whether it is still fresh, by the standard freshness rules (lifetime from the response header, age since the response was generated) so every tier agrees on when an entry is stale. [cite: paper:rfc9111] [tools: cache-patterns]
- Where serving a stale copy is not allowed, recompute a little before expiry instead: a probability that rises as expiry nears, scaled by the stored recompute time, spreads the refreshes with no lock and no stale answer. [cite: paper:optimal-probabilistic-stampede-prevention]

## Avoid
- Stale serving for prices, balances, permissions or any response where an old value causes a wrong action. [own: an outdated permission can grant access after removal]
- A shield tier with no failure path; when it is down, edges must fall back to the origin with a rate limit. [own: otherwise the shield is a single point of failure]
## Trade-offs
Users get fast, steady responses and the origin sees smooth load, at the cost of a known maximum age on what they read and an extra tier to run. Reverse to strict expiry when data correctness outweighs latency.

Reversal trigger: Add a shield tier when over 10 edge locations fetch the same object or origin hits stay above 5%; shorten the stale window to 60 s for data that must be fresh. [own: ten edges fetching the same object multiply origin load tenfold]

## Failure modes
- Background refresh keeps failing while stale content is served past its useful life. Detect with stale-served ratio and age of oldest served object.
- Origin load spikes at expiry boundaries. Detect with origin request rate against edge hit ratio.
## Alternatives
- Application-level refresh-ahead with a lock, built with cache-redis, see cache-aside-and-invalidation.
- none in tree for a shield tier.
