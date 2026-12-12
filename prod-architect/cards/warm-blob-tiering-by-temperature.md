---
id: warm-blob-tiering-by-temperature
cite: paper:f4
evidence: moderate
thresholds: stated
decision: when immutable blobs leave the fast triple-replicated tier for a warm tier with erasure coding and cross-site parity
tools: none
related: blob-and-object-storage, small-object-packing-and-in-memory-index, cache-sizing-and-admission, durability-and-recovery
---
## When
Preconditions: Blobs are immutable, their request rate falls with age, and you can plot requests per blob per day against blob age to find where the curve flattens. [own: the age curve is the input]
Scale: The warm store cut the effective replication factor of blobs from 3.6 to 2.8, or to 2.1 with cross-datacenter parity. [cite: paper:f4]
## Choose
- Classify blobs by temperature: age predicts request rate, so move blobs to the warm tier once their request rate per blob falls below what the cheaper tier's disks can serve. [cite: paper:f4]
- Keep the hot tier fully replicated for throughput and cache hits, and give the warm tier erasure coding within a site, since its low request rate does not need many copies. [cite: paper:f4]
- Reach the lower storage cost by adding a parity block across datacenters, which survives a site loss with fewer bytes than a second full copy. [cite: paper:f4]
- Serve warm reads with a front cache and accept the extra latency of a degraded read or remote parity reconstruction only for the rare lost block. [own: reconstruction reads cost more network and apply to a small share of reads]
- Choose the move age from your own curve, for example the age at which a blob gets fewer than one request per day, and review it each quarter. [own: assuming 1 request per day, tuned from the measured curve]
## Avoid
- Erasure-coding blobs that are still written or read heavily: repair and degraded reads dominate. [own: coding cost is paid per read of a rebuilt block]
- A single age threshold for all blob types: photos, exports and backups cool at different rates. [own: different access curves need separate thresholds]
## Trade-offs
Lower cost per stored byte against more network and compute on repair, a second system to run, and a migration job. Reverse when the warm tier's request rate per disk rises toward its limit or when read latency percentiles on the warm tier exceed the user-facing budget.

Reversal trigger: Move a blob to the warm tier after 90 days without reads, and move it back when over 1 read per month appears; tier only above 100 TB total. [own: 90 days unread suggests cold data]

## Failure modes
- Warm disks saturate on an access spike to old content. Detect with warm-tier requests per disk and the cache hit rate.
- Site loss with parity not yet written. Detect with the count of blobs lacking cross-site parity past the move deadline.
- Migration copy fails silently. Detect with a periodic checksum scrub of moved blobs against hot-tier hashes.
## Alternatives
- Single-tier object storage with lifecycle rules, with db-postgres holding blob references as in blob-and-object-storage.
- none in tree for an erasure-coded warm store.
