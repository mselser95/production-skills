---
id: cache-sizing-and-admission
cite: paper:tinylfu
evidence: moderate
thresholds: derived
decision: how big a cache is, what it admits and evicts, and whether it lives in process or remote
tools: cache-redis, cache-memcached
related: cache-aside-and-invalidation, backpressure-and-overload, cold-start-and-image-distribution, load-parameters-and-scaling-path, vector-similarity-index-choice, edge-cache-keys-and-ttl-policy, small-object-packing-and-in-memory-index, warm-blob-tiering-by-temperature, two-tier-process-and-shared-cache, cache-outage-fail-open-and-warmup, cache-replacement-policy-choice, cache-effectiveness-and-when-not-to-cache
---
## When
Preconditions: You can measure the access distribution (hit ratio versus cache size from a trace or counters), the working set per key group, and the latency of a miss. [own: sizing needs a measured trace, not a guess]
Scale: Revisit sizing when miss traffic exceeds 50 percent of the backend headroom, or when the hot set exceeds the memory of one node. [own: both figures are planning heuristics]
## Choose
- Size by the hot set, not by the data set: find the smallest size where the hit ratio curve flattens on a real trace, then add headroom. [own: the knee of the measured curve is the practical target]
- When the workload is skewed, use an admission filter that compares a candidate's recent frequency to the victim's before admitting it, with compact approximate counters, and keep a small recency window in front of the main cache so new items get a chance to build frequency. [cite: paper:tinylfu]
- In cache-redis, use the frequency-based eviction setting allkeys-lfu; the frequency sketch itself exists only in process, in the service code. [own: the remote modules do not implement the paper's admission filter] [tools: cache-redis]
- Use an in-process cache for small, read-mostly, very hot data where a network hop costs more than the staleness of a per-node copy; use a remote cache when many nodes need one consistent copy. [own: placement follows hop cost versus consistency need] [tools: cache-redis, cache-memcached]
- Put a compact membership filter in front of a store for lookups that mostly miss, accepting a small false positive rate but never a false negative. [cite: paper:space-time-trade-offs]
```yaml
cache:
  local:
    max_entries: 100000
    admission: frequency-sketch
  negative_filter:
    target_false_positive_rate: 0.01
```
- When the mix of recently used and frequently used keys shifts over the day and you cannot tune a policy parameter per workload, use a self-tuning replacement policy that keeps one list of keys seen once and one of keys seen at least twice, plus a history of recently evicted keys of each list: a hit in a history list shows which side was cut too small and moves the boundary toward it. [cite: paper:arc-self-tuning-cache]
- Under LRU, memory below the size of a repeated loop buys no hits, because each entry is evicted just before its next use; replay a policy ranked by reuse distance (other distinct entries touched between two uses) before adding memory. [cite: paper:lirs-replacement-policy]

## Avoid
- Plain LRU alone on scan-heavy or one-hit-wonder traffic, which lets a scan flush the hot set. [cite: paper:tinylfu]
- A negative filter on data that is deleted often, since a plain filter cannot remove entries. [cite: paper:space-time-trade-offs]
- Sizing the cache to hold everything just because memory is available. [own: cost and warm-up time grow with size]
## Trade-offs
Reverse when the filter or sizing work does not raise hit ratio on a replayed trace: fall back to plain eviction and a larger cache. [own: measure before keeping complexity]
Admission filters spend a little memory and CPU per access to raise hit ratio. In-process caches give the lowest latency but duplicate data per node and invalidate slowly. A filter saves a remote lookup at the cost of rebuilds and false positives.

Reversal trigger: Remove the admission filter when a trace replay shows under 1 point of hit ratio gained or the filter uses over 5% of the cache's memory; on a seeded Zipf trace 5 percent more items bought under 0.5 point, so 1 point is the floor to beat, but replay a production trace with the filter on and off. [cite: bench:cache-admission-hit-ratio]

## Failure modes
- Hit ratio decays after a traffic shift because counters are stale. Detect with hit ratio per hour against baseline.
- A scan or batch job evicts the hot set. Detect with eviction rate spikes correlated with the job schedule.
- Per-node copies diverge. Detect with a sampled comparison of hot keys across nodes.
- A filter saturates and false positives climb. Detect by measuring the share of filter hits that miss in the store.
## Alternatives
- Remote cache, built with cache-redis: wins for shared state and values above the node memory budget.
- Remote cache, built with cache-memcached: wins for plain key value at high fan-in with simple eviction.
- Local cache library inside service code: none in tree.
- Read replicas, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): win when the miss path must stay fresh and cheap.
