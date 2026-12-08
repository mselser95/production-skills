---
id: ttl-budget-and-jitter
cite: paper:rfc9111
evidence: moderate
thresholds: derived
decision: how long an application cache entry lives and how much random spread its lifetime gets, given the staleness budget and the cost of a miss
tools: cache-redis
related: cache-aside-and-invalidation, stale-while-revalidate-and-origin-shield, edge-cache-keys-and-ttl-policy, stampede-protection-choice, negative-caching-and-poisoning, cache-invalidation-strategy-choice, read-through-and-refresh-ahead-choice
---
## When
Preconditions: You have a staleness budget in seconds per key class, the replica lag that feeds the cache, and the origin cost of one miss (milliseconds and queries). [own: a TTL with none of the three is a guess]
Scale: Applies to every cache entry; the spread matters most when more than 10000 keys are written in the same second, as after a deploy or a bulk load. [own: 10000 keys over a 24 s expiry window is 417 expiries per second, against 10000 with none]
## Choose
- Set the TTL from the budget, not from habit: TTL = staleness budget minus replica lag minus one typical refill time, so a 60 s budget with 5 s lag and 1 s refill gives 54 s. [own: 60 - 5 - 1 = 54 s]
- Give each key class its own TTL by miss cost and change rate: seconds for hot mutable rows, minutes for derived summaries, hours only where an explicit invalidation exists. [own: lifetime is the worst-case time to correct an error without invalidation]
- Add random spread of plus or minus 10 to 20 percent of the TTL to every set, so entries written together expire over a window instead of one second: 10000 keys on a 60 s TTL with plus or minus 20 percent (a 24 s window) expire at about 417 per second instead of 10000. [own: 10000 / 24 s = 417 per second] [tools: cache-redis]
- For the freshness and age arithmetic of HTTP tiers see stale-while-revalidate-and-origin-shield; do not let a heuristic lifetime stand in for a decision: derive freshness from an explicit lifetime on every response, since the fallback guess is a fraction of the time since the last change. [cite: paper:rfc9111]
- For one hot key with an expensive recompute, jitter is not enough, because a single key expires once; recompute it early with a probability that rises toward expiry, scaled by the stored recompute time, see read-through-and-refresh-ahead-choice. [cite: paper:optimal-probabilistic-stampede-prevention]

## Avoid
- The same TTL for every class, which makes the shortest budget the cost of all of them. [own: a 5 s budget applied to rarely changing data multiplies origin reads by 12 versus 60 s]
- Spread so wide that the staleness budget is exceeded: the worst age is TTL x (1 + spread), so check that bound. [own: 60 s with 20 percent spread peaks at 72 s]
## Trade-offs
A shorter TTL buys freshness and costs origin reads: at a 5 s TTL one key costs at most 12 loads a minute, at 60 s at most 1. Symmetric jitter leaves the average life unchanged and shortens the shortest one by the spread. Reverse a TTL when the hit ratio of a class stays below 80 percent for a week: the TTL is shorter than the reuse interval of its keys. [own: hit ratio under reuse is bounded by TTL over inter-arrival time]
## Failure modes
- Keys written together expire together: detect with a sawtooth in origin read rate whose period equals the TTL.
- The budget was met on paper and violated through lag: detect with age-at-read samples above the budget.
- Spread is configured as zero in one client library: detect with an expiry-time histogram that shows spikes.
## Alternatives
- cache-redis: sets a TTL per key with EX or PX and jitter in the client; its README states the pattern and the shipped config bounds memory.
- none in tree: explicit invalidation from the change stream (change-data-capture card) wins when the budget is below the shortest tolerable TTL.
- none in tree: HTTP lifetimes at a CDN follow edge-cache-keys-and-ttl-policy.
