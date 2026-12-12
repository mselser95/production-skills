---
id: cache-outage-fail-open-and-warmup
cite: paper:metastable-failures-distributed-systems
evidence: moderate
thresholds: derived
decision: whether the cache is a hard dependency or fails open, how the origin is shielded when the cache is lost or cold, and how a replacement cache is warmed
tools: cache-redis, cache-memcached
related: cache-aside-and-invalidation, cache-sizing-and-admission, backpressure-and-overload, stampede-protection-choice, cold-start-and-image-distribution, cache-effectiveness-and-when-not-to-cache, circuit-breaker-and-bulkhead-isolation
---
## When
Preconditions: You know the cache hit ratio h, the request rate, and the most load the origin can serve without breaching its latency target (origin capacity). [own: the three give the load on a total cache loss]
Scale: Origin load after a cold start is rate x (1 - h); at 95 percent hits and 4000 reads per second the origin sees 200 per second normally and 4000 when the cache is empty, 20 times more. [own: 4000 x 0.05 = 200, 4000 / 200 = 20]
## Choose
- Decide per path: if origin capacity is at least rate x (1 - h_cold) where h_cold is the hit ratio of an empty cache, fail open (a cache error is a miss); if not, the cache is a hard dependency and must be built and operated as one, or the origin scaled. [own: capacity against cold load is the whole test]
- Fail open with short client timeouts so a dead cache costs milliseconds, not the request, and with a circuit breaker that stops asking a failing node; the shipped values are connect 1 to 2 s and read and write 100 to 500 ms in the Redis README, and 50, 30 and 30 ms in the memcached ring file. [own: a 30 s timeout multiplies in-flight requests by 1000 versus a 30 ms one] [tools: cache-redis, cache-memcached]
- Add load shedding at the origin for the case where fail-open is not enough: reject or serve degraded results above the origin's concurrency limit, because a system that can only recover when load drops can stay overloaded after the trigger is gone. [cite: paper:metastable-failures-distributed-systems]
- Warm a replacement cache before it takes traffic, from the old cache or a replay of recent hot keys, and ramp traffic over minutes in steps: at 4000 reads per second admitting 10 percent first caps origin load at 400 per second until hits recover. [own: 4000 x 0.1 = 400]
- Separate a failed cache node's traffic into a small short-lived pool that absorbs its keys, so a single node loss does not become a miss wave for those keys on the origin. [cite: paper:memcache-at-scale]
- Accept that a restart empties the cache by design and test it: the shipped config has no persistence, so a restart is a cold start. [own: the module sets no snapshot or append-only file] [tools: cache-redis]
## Avoid
- Retrying failed cache reads and failed origin loads at full rate, since retries stack on the overload and keep it going. [cite: paper:metastable-failures-distributed-systems]
- Sizing the origin for the hit ratio instead of the cold ratio and calling the cache capacity planning. [own: the cache makes load 20 times lower only while it works]
- Restarting all cache nodes together in a rollout. [own: it is a simultaneous total cold start]
## Trade-offs
Fail-open keeps availability and exposes the origin; shedding protects it and drops requests. Warm-up costs a copy job and a longer cutover. Reverse to a hard dependency (and replicate) when the cold load exceeds origin capacity by a margin you cannot buy.

Reversal trigger: Make the cache a hard dependency, and replicate it, when the cold-cache load on the origin exceeds 100% of its capacity and shedding would drop over 5% of requests. [own: losing over a twentieth of requests to shedding exceeds a common availability budget]

## Failure modes
- Cache down and origin saturates: detect with the cache-down alert together with origin latency above target, and treat the pair as paging.
- Origin stays overloaded after the cache returns: detect with origin queue depth that does not fall within 5 minutes of hit ratio recovery.
- Warm-up fills with cold keys: detect with hit ratio after warm-up below the pre-failover baseline.
## Alternatives
- cache-redis: a cold start is the designed state; its alerts include a cache-down and a low hit ratio rule.
- cache-memcached: a node loss remaps about one over N of the keys on its ring, so a bigger ring shrinks the wave.
- none in tree: origin concurrency limits, see backpressure-and-overload.
