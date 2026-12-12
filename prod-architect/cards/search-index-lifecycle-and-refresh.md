---
id: search-index-lifecycle-and-refresh
cite: paper:earlybird-real-time-search
evidence: moderate
thresholds: derived
decision: once a separate search index exists, how often new writes become searchable (refresh interval), how many shards each index has, and how time-ordered data is rolled into new indexes and expired
tools: db-opensearch
related: search-index-vs-database, log-retention-and-compaction-choice
---
## When
Preconditions: A separate search index already holds append-mostly documents (orders, events, log lines), you know the freshness the product promises in seconds, and you know the retention the business or the law requires in days. [own: freshness sets the refresh interval and retention sets the expiry, so both must be written down first]
Scale: One shard per index is enough while an index stays below the module's 30 GB rollover figure, inside its 10 to 50 GB target band per shard; beyond that, roll over to a new index before adding shards. [own: assuming a shard stays inside that band, it recovers and merges in minutes rather than hours]
## Choose
- Set the refresh interval to the freshness promise and no shorter: 1 s, 5 s or 30 s are the module's allowed values; each refresh creates a small segment that later merges cost write capacity to combine. [cite: paper:earlybird-real-time-search] [tools: db-opensearch]
- Write through an alias to the current index and roll over by age or size to a fresh one, so no index grows without bound and a bad mapping is fixed in the next index. [own: an existing field's type cannot change in place (new fields can be added), so a type fix goes into the next index] [tools: db-opensearch]
- Expire by deleting whole indexes through a lifecycle policy, never by deleting documents one by one; set the minimum retention in the policy itself and keep it at or above the contractual period. [own: deleting an index frees disk at once, whereas document deletes leave tombstones until a merge] [tools: db-opensearch]
- Fix shard and replica counts in the index template, with one shard per small index and, in the multi-node setup the module's README describes, at least 1 replica where a node loss must not stop search; the module's single node auto-expands replicas between 0 and 1. [own: assuming one replica per shard, a node loss leaves a full copy to serve queries] [tools: db-opensearch]
- Cap the total shard count per node and watch it; each shard carries fixed memory and file-handle cost whatever its size. [own: thousands of tiny indexes exhaust a node before data volume does] [tools: db-opensearch]
- When the corpus, analyzer or mapping changes, build a complete new index from the source and swap it in, since built index files never change; use incremental segment updates instead once the full build time exceeds the freshness promise or only a small share of documents changes per cycle. [cite: ddia1:ch10]
## Avoid
- A refresh interval of 1 s for bulk loads; pause or lengthen it during the load and restore it after. [own: per-second segments during a bulk write multiply merge work for no reader benefit]
- Many tiny daily indexes with several shards each for low volume; shards, not bytes, become the limit. [own: 30 daily indexes x 5 shards is 150 shards for a few gigabytes]
## Trade-offs
A short refresh gives fresh results and costs write throughput and merge work; a long one saves capacity and lets results lag. More shards parallelise one big index but add overhead per query and per node. Reverse the refresh choice when the freshness canary stays under half the promise for a month. [own: assuming headroom of 2 x, the interval can be lengthened to save capacity]

Reversal trigger: Lengthen the refresh interval from 1 s to 30 s when indexing uses over 30% of search CPU; roll an index at about 50 GB per shard. [own: 30 percent of CPU spent on indexing is the usual cap]

## Failure modes
- New documents are not searchable in time. Detect with a canary document polled until visible, alerting above the freshness promise.
- The lifecycle policy stops attaching to new indexes, so they never roll or expire. Detect with a count of indexes in the family whose policy id is empty.
- Shard count nears the per-node cap. Detect with the shards-per-node gauge above 80 percent of the limit.
## Alternatives
- A single-node search engine with a pinned template, rollover alias and lifecycle policy, built with db-opensearch; the module ships no multi-node topology. [tools: db-opensearch]
- Full-text indexes in the primary instead of a lifecycle: see search-index-vs-database, built with db-postgres. [tools: db-postgres]
