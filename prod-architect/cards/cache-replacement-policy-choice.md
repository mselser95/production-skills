---
id: cache-replacement-policy-choice
cite: paper:arc-self-tuning-cache
evidence: moderate
thresholds: derived
decision: which entry a full cache evicts (recency, frequency, a self-tuning mix, or reuse distance), and when the choice is worth more than adding memory
tools: cache-redis
related: cache-sizing-and-admission, two-tier-process-and-shared-cache, cache-effectiveness-and-when-not-to-cache
---
## When
Preconditions: The cache is full and evicting, you can capture a trace of keys with entry sizes from production, and you can replay it against a candidate policy at the planned memory size. [own: the choice is only meaningful where the working set exceeds capacity]
Scale: Spend effort on the policy when a replay shows more than 5 points of hit ratio between the best and worst candidate at the planned size; below that, buy memory or keep the default. [own: 5 points is an assumed materiality bar to replace with your miss cost]
## Choose
- Decide by replaying your own trace: run each candidate at the planned size, compare request hit ratio and byte hit ratio, and take the simplest policy within your chosen margin of the best. [own: published results come from other traces and other sizes]
- Use recency (LRU or an approximation of it) when popularity moves within the staleness window and one-time scans are rare. [own: recency adapts at once and costs no counters]
- Use frequency with aging when popularity is stable and skewed; in cache-redis that is allkeys-lfu with its log factor and decay time, which the shipped conf fixes. [own: the conf sets lfu-log-factor and lfu-decay-time] [tools: cache-redis]
- When the recent-versus-frequent mix drifts and no one retunes a parameter, prefer a policy that adapts the split between once-seen and repeatedly-seen entries on its own, steered by hits on the keys it recently evicted; a one-time scan then cannot push out entries that were already reused. [cite: paper:arc-self-tuning-cache]
- For cyclic access over a set a little larger than the cache, recency order evicts each entry just before it is needed again; use a policy keyed on reuse distance, the count of other distinct entries touched between two uses, so part of the cycle stays resident. [cite: paper:lirs-replacement-policy]
```sh
# valkey.conf: frequency eviction, fixed by the module
maxmemory-policy allkeys-lfu
lfu-decay-time 1
```
## Avoid
- Picking the policy with the best published curve without replaying your trace; the ranking flips with the access pattern and the size. [own: no policy wins on every workload]
- Counting entries instead of bytes when value sizes differ widely, because evicting one large value frees room for many small ones and the hit ratios disagree. [own: request hit ratio and byte hit ratio rank policies differently]
- Adopting a history-based policy without budgeting memory for its history: the lists of evicted keys hold keys and metadata, not values, but they grow with the cache entry count. [cite: paper:arc-self-tuning-cache]
- Switching the policy to fix a miss storm caused by synchronised expiry or a cold start; see ttl-budget-and-jitter and cache-outage-fail-open-and-warmup. [own: eviction order does not change what expires together]
## Trade-offs
A smarter policy costs counters or history lists per entry and more code to reason about; a larger cache costs money and warm-up time. Reverse to the engine default when a replay shows less than the materiality bar, or when the policy is not available in the engine you run and a library would add a dependency for a small gain. [own: complexity must pay in measured hit ratio]

Reversal trigger: Return to the engine default eviction when a trace replay shows less than 2 points of hit ratio gained, since that gain is less than the cost of 10% more memory. [own: two points of hit ratio on a hot path outweigh 10 percent more memory in many bills]

## Failure modes
- Hit ratio falls after a nightly scan or export job: detect with hit ratio per hour against eviction rate, and compare with the job schedule.
- Frequency counters stay high for keys that went cold: detect with the age of evicted entries rising while the hit ratio on recent keys drops.
- A policy tuned on last quarter's trace no longer fits: detect by replaying one fresh day of keys each month and alerting when the gap to the current policy exceeds the bar.
## Alternatives
- cache-redis with allkeys-lfu: wins for skewed, stable popularity with no code change.
- cache-redis switched to allkeys-lru: wins when recency drives reuse and a replay says so.
- cache-memcached with its built-in simple eviction: wins for plain key-value traffic where the policy gap is under the bar.
- In-process cache library with an admission filter, none in tree: wins for the small hot tier in two-tier-process-and-shared-cache.
