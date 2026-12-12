---
id: write-path-cache-pattern-choice
cite: paper:tao
evidence: moderate
thresholds: derived
decision: when writes go through the cache layer (write-through) or are acknowledged from it and flushed later (write-behind), and what each loses on a crash; delete-after-commit is the default in cache-aside-and-invalidation
tools: cache-patterns, cache-redis
related: cache-aside-and-invalidation, cache-consistency-at-scale, read-through-and-refresh-ahead-choice
---
## When
Preconditions: You know the write rate per key, the share of writes that are read back within the staleness budget, and whether a lost acknowledged write is acceptable (almost never for money or inventory). [own: write-behind is only safe for data a replay or a user retry can rebuild]
Scale: Revisit when a key group takes more than 50 writes per second or when more than 30 percent of writes are read back within seconds. [own: both figures are assumed thresholds for when delete-after-commit costs one extra read per write]
## Choose
- Start from delete-after-commit as cache-aside-and-invalidation decides, and leave it only for the cases below. [own: the default needs no second mechanism] [tools: cache-redis, cache-patterns]
- Use write-through where one layer owns both the cache and the database for an object family: the write goes through that layer, which commits and then updates or invalidates its own copies, and that single owner serialises races. [cite: paper:tao]
- Pick write-through over delete-after-commit only when the read-back share is high enough that the extra read after each delete matters: at 100 writes per second with 60 percent read back, deletion adds about 60 origin reads per second. [own: 100 x 0.6 = 60 extra reads per second]
- Treat write-behind (acknowledge from the cache, flush to the database later) as a durability decision, not a latency trick: the loss window on a crash is the flush interval plus the queue depth divided by the drain rate, so bound all three and persist the queue. [own: at 500 writes per second, a 2 s flush and a backlog of 1000 drained at 500 per second, a crash loses up to 2000 acknowledged writes by 500 x 2 + 1000] [tools: cache-redis]
- Where write-behind is accepted, make the flush idempotent and keyed by a version, so a replay after a crash cannot apply an old write over a new one. [own: retries after an uncertain flush apply writes twice otherwise]
## Avoid
- Write-behind on a cache configured to evict or restart empty, since the pending writes live only in memory that the policy is allowed to discard. [own: the shipped cache config uses allkeys eviction and no persistence, so it holds nothing durable] [tools: cache-redis]
- Write-through that fails the user write when the cache is down, for a cache that is only an optimisation. [own: it turns a cache outage into a write outage]
## Trade-offs
Delete-after-commit is simplest and survives every crash order but pays a miss after each write. Write-through saves that miss and couples write latency to the cache. Write-behind buys write throughput and pays in a loss window. Reverse write-behind to write-through the first time a flush backlog reaches the loss budget.

Reversal trigger: Use write-behind only when a crash window of 1 s of lost writes is acceptable and write rate exceeds 5 times what the store sustains; otherwise write through. [own: five times the store rate makes write-behind necessary]

## Failure modes
- A crash between database commit and cache update leaves an old value: detect with a sampled comparison of cache and database whose disagreement outlives the budget.
- The write-behind queue grows without limit when the database slows: detect with queue age above the flush interval and alert before it equals the loss budget.
- A flush replay overwrites a newer row: detect with version-regression counts at the database.
## Alternatives
- cache-redis in cache-aside mode: wins for almost every path; the shipped config is a cache only.
- cache-redis with its durable overlay (AOF, no eviction): wins only when pending writes must survive a restart and the flush is still idempotent.
- A queue before the database (broker-kafka): wins when write-behind is really asynchronous ingestion and the log is the durable part.
