---
id: stampede-protection-choice
cite: paper:memcache-at-scale
evidence: moderate
thresholds: derived
decision: which mechanism stops many concurrent misses on one expiring or evicted key from reaching the origin (in-process single-flight, a cross-instance lease, early probabilistic refresh, or serving stale)
tools: cache-memcached, cache-redis
related: cache-aside-and-invalidation, stale-while-revalidate-and-origin-shield, hot-key-and-skew-mitigation, backpressure-and-overload, ttl-budget-and-jitter, cache-outage-fail-open-and-warmup, read-through-and-refresh-ahead-choice
---
## When
Preconditions: One key group gets more than 100 reads per second, one origin load of it takes more than 50 ms, and you know the origin's spare concurrency (queries it can run beyond normal traffic) and how many service instances share the key. [own: concurrent loads at expiry = reads per second x load seconds, so 100 x 0.05 = 5 and 2000 x 0.15 = 300]
Scale: Needed when reads per second x load time (in seconds) exceeds the origin's spare concurrency, for example 300 simultaneous loads against about 40 spare connections. [own: the 300 and the 40 are an assumed hot key and an assumed pool]
## Choose
- Start with in-process single-flight: one load per key per instance, the other local callers wait on it; with I instances the origin sees at most I loads per expiry instead of reads x load time. [own: 20 instances give 20 loads instead of 300] [tools: cache-redis]
- Move to a cross-instance lease when I loads still exceed the origin's spare concurrency: on a miss the cache hands one caller a token to refill and tells the rest to wait or serve the old value, and the token is issued at most once per key per fixed interval. [cite: paper:memcache-at-scale] [tools: cache-memcached]
- Choose that interval and the refill deadline together: if the winner dies, the others wait at most one lease term, so the term must exceed the p99 load time plus clock error and stay far below the staleness budget. [cite: paper:leases]
- With a plain Redis lock, set it with NX and an expiry and never delete it: the shipped module does not grant the compare-and-delete script, so let the PX expiry release it, and let the loser serve the previous value or retry with random backoff. [own: an unconditional delete can free another caller's lock after a slow load outlives its expiry] [tools: cache-redis]
- Use early probabilistic refresh (recompute a little before expiry with odds rising as expiry nears, scaled by the measured recompute time) when one recompute costs more than about 500 ms and no caller may block on it. [own: a 500 ms wait is already half a typical 1 s page budget] 
- Where a slightly old value is acceptable, answer from the stale copy and refresh once in the background; the stale window is part of the TTL decision, see stale-while-revalidate-and-origin-shield. [own: serving stale turns a miss wait into zero added latency]
```sh
mg app:v3:price:42 N30 v c t
# W: refill it; Z: another caller refills
```
- To spread refills without a lock, store the measured recompute time with the value and let each reader recompute early with a probability that grows as expiry nears and with that recompute time; no coordination is needed, and the paper proves the scheme is optimal in its model. [cite: paper:optimal-probabilistic-stampede-prevention] [tools: cache-redis]

## Avoid
- Letting every instance retry a failed refill at full rate with no backoff, since retries add load exactly when the origin is struggling and can keep it overloaded. [cite: paper:metastable-failures-distributed-systems]
- A lock or lease with no expiry, or a term shorter than the load, because a crashed holder blocks the key or a slow one admits a second loader. [cite: paper:leases]
- Single-flight on a key whose load can hang with no deadline, because every waiter then hangs behind it. [own: waiters inherit the slowest member of the group]
## Trade-offs
In-process single-flight costs nothing but a map and still leaves I loads; a lease adds a round trip on the miss path and a wait state to every client. Early refresh needs the recompute time stored beside the value and wastes a few extra loads. Reverse toward the simpler option when the miss storm never exceeds the origin's measured headroom: [own: below the headroom the extra mechanism is cost with no benefit].
## Failure modes
- The winner crashes and waiters pile up until the term ends: detect with p99 read latency spiking by about one lease term after deploys, and a count of waiters per key.
- Waiters give up and all fall through to the origin together: detect with origin concurrent queries per key above 1 in the query log.
- Early refresh keeps firing because the stored recompute time is wrong: detect with refreshes per key per TTL above 2.
## Alternatives
- cache-memcached meta-protocol leases: wins when many instances in many languages share the cache and the client library can speak raw meta commands.
- cache-redis with in-process single-flight and an NX lock: wins when only a few instances exist or the client library lacks meta support.
- Origin-side request coalescing, none in tree: wins when the cache is a CDN you do not run.
