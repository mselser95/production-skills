---
id: read-through-and-refresh-ahead-choice
cite: paper:optimal-probabilistic-stampede-prevention
evidence: moderate
thresholds: derived
decision: whether the caller or the cache layer runs the loader on a miss (cache-aside versus read-through), and whether hot entries are recomputed before they expire (refresh-ahead)
tools: cache-redis, cache-patterns
related: stampede-protection-choice, stale-while-revalidate-and-origin-shield, ttl-budget-and-jitter, write-path-cache-pattern-choice, per-user-and-authorization-caching
---
## When
Preconditions: You know the loader's cost in milliseconds, its read rate per key, and whether several services or languages share the loader's logic. [own: each option moves where the loader lives]
Scale: Consider refresh-ahead when one recompute takes more than 200 ms and the same key is read more than once per second. [own: both figures are assumed points below which a miss wait is cheap]
## Choose
- Keep the loader in the caller (cache-aside) while one service owns the path; use read-through, with the loader inside one cache layer, when several services or languages need the same load, coalescing and error rules. [own: one owner means one place for coalescing, timeouts and the error policy]
- In read-through, give the layer the same duties the caller would have: one load per key at a time, a deadline on the loader, and a stated answer when it fails (serve stale, or error). [own: moving the loader moves its failure modes with it]
- For refresh-ahead without a scheduler, store the measured recompute time with the value and let each read recompute early with a probability that rises as expiry nears and with the recompute time, so expiries spread out and few callers recompute together. [cite: paper:optimal-probabilistic-stampede-prevention] [tools: cache-redis]
- For a fixed hot set, refresh from a job at a fraction of the TTL (for example 0.8), only keys read since their last refresh, with a cap on concurrent refreshes. [own: refreshing unread keys spends origin capacity on entries nobody wants]
- Where a slightly old answer is allowed, serve the stale entry while one refresh runs in the background; see stale-while-revalidate-and-origin-shield. [cite: paper:rfc5861]
## Avoid
- Refreshing every key on a timer regardless of reads: origin load becomes keys x refresh rate for entries that are never read. [own: the cost scales with key count, not with demand]
- An unbounded queue of refresh jobs: a slow origin makes it grow until memory runs out. [own: refresh work needs the same bound as any queue]
- A read-through layer that caches per-user answers without the principal in the key; see per-user-and-authorization-caching. [own: a shared loader widens the blast radius of a missing key part]
## Trade-offs
Read-through concentrates the loader and its coalescing in one layer at the cost of a layer to run and a dependency on its availability; refresh-ahead trades extra origin loads for fewer waits on hot keys. Reverse to plain cache-aside with single-flight when recompute is cheaper than the added moving part. [own: below the scale line a miss wait is already cheap]

Reversal trigger: Add refresh-ahead only when a miss costs over 500 ms and the top 100 keys carry over 50% of reads; otherwise keep cache-aside. [own: 500 ms misses are where users feel a recompute]

## Failure modes
- Refreshes outrun reads: detect with refreshes per key per TTL above 2 and entries refreshed but not read.
- The shared layer is down and every service stalls: detect with loader error rate and p99 per service during the outage.
- The stored recompute time is stale and early refresh fires too often or too late: detect with the share of reads that find an expired entry.
## Alternatives
- cache-redis with in-process single-flight and the stored recompute time: wins for few instances and one owning service.
- Origin-side coalescing, none in tree: wins when the cache is a CDN you do not run.
- Read replicas, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): win when the loader is a database read that a replica serves fast enough.
- Read-through and refresh-ahead as contracts with test vectors, from cache-patterns: the contract's bound is the number your staleness budget must include, and the vectors run against a reference with a fake store and a scripted clock, so a service's own layer must adapt to them and run them in its CI; the library is not a deployable client.
