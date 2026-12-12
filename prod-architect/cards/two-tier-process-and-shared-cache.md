---
id: two-tier-process-and-shared-cache
cite: paper:tao
evidence: moderate
thresholds: derived
decision: whether a read path uses only a shared cache, an in-process cache in front of it, or both tiers, and how the process tier stays correct and affordable
tools: cache-patterns
related: cache-sizing-and-admission, cache-aside-and-invalidation, cache-consistency-at-scale, cache-key-design-and-versioning, cache-replacement-policy-choice, cache-invalidation-strategy-choice
---
## When
Preconditions: A shared cache already serves the path, its network hop (for example 0.5 ms median, 3 ms at p99) is a visible part of the read latency, and a small set of keys takes most reads. [own: the 0.5 and 3 ms are assumed intra-zone hop times to be replaced by measurement]
Scale: Consider a process tier when the hottest 1000 keys take more than 50 percent of reads and the replicas number more than 10. [own: both are assumed thresholds, replicas sets the invalidation fan-out]
## Choose
- Keep one authoritative shared tier and treat any process tier as a short-lived copy of it, never as a second source: the tiered social-graph store does this with an outer set of followers that serve reads and a leader tier that owns writes and the database. [cite: paper:tao]
- Size the process tier by memory per replica: hot keys x value bytes x replicas must stay below the headroom, so 1000 keys x 20 KB x 50 replicas is 1 GB of the fleet's memory for what one shared node holds in 20 MB. [own: 1000 x 20 KB = 20 MB per replica, times 50 replicas = 1 GB]
- Fill the process tier for min(its few-second TTL, the shared entry's remaining life) so the worst age stays the shared tier's TTL; filled for its full TTL the two add (5 s plus 30 s is 35 s). [own: a copy that dies with the entry it was copied from adds no age; a full-TTL copy of a nearly expired entry does] [tools: cache-patterns]
- Choose invalidation by writes per second times replicas: at 10 writes per second on cached keys and 50 replicas that is 500 messages per second, so push invalidations over a broker only if the TTL alone is too stale, otherwise let the short TTL do the work. [own: 10 x 50 = 500 messages per second] [tools: cache-patterns]
- Admit a key to the small process tier only when its estimated recent frequency exceeds that of the entry it would evict, using compact approximate counters that are periodically halved so that old popularity fades; this keeps keys read once from displacing hot ones within a fixed memory budget. [cite: paper:tinylfu]
## Avoid
- A process tier on values that must be consistent across replicas within one request, such as balances or permissions, because replicas disagree for up to the TTL. [own: each replica expires its copy at a different moment]
- Relying on the shared cache's push-invalidation feature for the process tier when the app role is denied it; the shipped redis config refuses client tracking so other services' key names cannot leak. [own: that denial is a deliberate rule in the module config]
- Unbounded process memory, since a per-replica cache is multiplied by the replica count and competes with the heap. [own: an out-of-memory kill empties the tier and sends the load to the shared one]
## Trade-offs
A process tier removes the network hop and offloads the shared cache, and costs memory per replica, a second staleness term and cold copies after every restart. Reverse (drop the process tier) when the shared-tier hit already meets the latency target or when invalidation lag shows up in user-visible bugs.

Reversal trigger: Add the in-process tier when the shared cache round trip exceeds 1 ms and the hottest 1000 keys serve over 50% of reads; drop it when its staleness causes over 1 incident per quarter. [own: 1 ms network hop against nanoseconds in process]

## Failure modes
- Replicas serve different values for the same key: detect with a canary that reads one key from every replica and alerts on disagreement beyond the TTL.
- A deploy empties every process tier at once and the shared tier takes the full load: detect with shared-tier requests per second doubling during a rollout; roll replicas in small batches.
- Process memory grows with key cardinality: detect with heap use per replica against the tier's configured bound.
## Alternatives
- cache-redis alone: wins when the hop cost is under the latency target; the module also fixes the eviction policy and denies client tracking.
- cache-memcached alone: wins when values are small and many clients in several languages share one ring.
- A broker (broker-nats) for invalidation messages: wins when the TTL alone is too stale and writes are rare.
