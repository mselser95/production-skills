---
id: read-your-writes-over-derived-views
cite: paper:memcache-at-scale
evidence: moderate
thresholds: derived
decision: how a user who just wrote sees that write in a derived view (cache, search index, read model) that is filled asynchronously
tools: cache-redis, broker-kafka, db-postgres, db-opensearch
related: leader-follower-read-consistency, derived-data-and-reprocessing, cache-consistency-at-scale
---
## When
Preconditions: A write goes to the source of truth and reaches a derived view through a cache fill, a change stream or an indexer, and you have measured the p99 lag from commit to visible in seconds. [own: the lag figure decides which option is worth its cost]
Scale: If p99 lag is under 1 second and a page reloads in 2 seconds, most users never notice; at a lag above 5 seconds a user who saves and refreshes sees stale data on most saves. [own: assuming a refresh about 2 seconds after the save]
## Choose
- Return the written row in the write response and let the client render that, instead of re-reading the derived view; this costs nothing and covers the single-screen case. [own: the writer already holds the new state]
- For reads that must go through the view, have the write return a position (commit sequence number or log offset) and let the read wait until the view reports it has applied that position, with a cap of about 1 second before falling back to the source. [own: bounded wait keeps the page latency predictable] [tools: broker-kafka]
- Alternatively set a short-lived per-user marker at write time (time to live a little above the p99 lag) and route that user's reads for the affected entity to the source of truth while the marker lives; the paper's own marker is per key and removed by the invalidation, so per-user plus a time to live is our variation. [own: a time to live bounds how long the writer reads the source] [tools: cache-redis]
- Make the guarantee per session or per user, not global: other users only need eventual freshness, so the source of truth sees reads from the writer alone. [own: limits the extra load to the writers' own reads]
- For a cache, delete (not update) the entry after the commit AND guard fills with a lease or version, so a fill that read the database before the write is rejected; delete alone leaves a window where an old read sets the stale value afterwards. Fill races are detailed in cache-consistency-at-scale; this card only adds the writer-visibility rule. [cite: paper:memcache-at-scale] [tools: cache-redis]
## Avoid
- Sticky routing to one replica as the only mechanism; a failover or a second device breaks it silently. [own: the guarantee then lives in routing state that is lost on a restart]
- Writing the cache and the database from the request path with no ordering; two writers can leave the older value in the cache. [cite: paper:memcache-at-scale]
- Waiting without a cap; a stalled indexer then stalls every page. [own: a wait with no bound turns derived lag into an outage]
## Trade-offs
Position waiting is exact but needs the view to expose its applied position; the marker is approximate and cheap. Both add source-of-truth reads for the writer, which is a small fraction of traffic when writes are rare relative to reads.

Reversal trigger: Fall back to reading the source for a user's own writes when derived lag exceeds 1 s at p99; drop the extra path when lag stays under 200 ms. [own: one second is a typical interactive follow-up delay]

## Failure modes
- Fallback to the source on most reads, because lag exceeds the wait cap. Detect with the fraction of reads that hit the cap, alert above a few percent.
- Marker expires before the view catches up. Detect by comparing the marker time to live with the p99 lag gauge.
- Stale reads for a user after a write. Detect with a synthetic write-then-read probe per view.
## Alternatives
- Read from the primary for the writer, see leader-follower-read-consistency, built with db-postgres: its one server is the primary, so every read is read-your-writes until a replica is added.
- Marker keys and delete-on-write, in cache-redis.
- Applied-offset tracking on the consumer, in broker-kafka.
- Search index as the derived view, built with db-opensearch: refresh_interval is 5 s, so a document is searchable up to 5 s after the write returns and a search is never read-your-writes; get by id is real-time, and the refresh-wait parameter is for tests that must see their own write, not for the request path.
