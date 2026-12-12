---
id: storage-layers-and-geo-replication
cite: paper:windows-azure-storage
evidence: strong
thresholds: derived
decision: how to layer a cloud object or table store, which replication is synchronous within a site, and what asynchronous cross-region copying costs on failover
tools: none
alternatives: none
related: blob-and-object-storage, multi-region-write-topology, leader-failover-and-sync-replication
---
## When
Preconditions: You build or choose a store for blobs, tables or queues that must survive the loss of a node, a rack and a region, and you know the recovery point (how much recent data may be lost) you can accept after a region failure. [own: the recovery point decides sync against async across regions]
Scale: Data above tens of terabytes, or any store that spans more than 2 regions. [own: thresholds chosen here, assuming one site cannot hold more]
## Choose
- Split the store in layers: an append-only storage layer that replicates bytes, and a layer above it that maps names or keys to ranges and balances load; each can scale and fail separately. [cite: paper:windows-azure-storage]
- Replicate every write synchronously to several nodes in different failure domains inside one site before acknowledging; give strong consistency inside the site. [cite: paper:windows-azure-storage]
- Copy to another region asynchronously and say so in the contract: after a region failover the newest acknowledged writes can be missing. [cite: paper:windows-azure-storage]
- Keep new data fully replicated and convert sealed, no-longer-appended data to erasure coding to lower the storage overhead. [cite: paper:windows-azure-storage]
- Partition the key range dynamically and move ranges away from a node that is hot; split a range rather than the whole table. [cite: paper:windows-azure-storage]
- Publish the recovery point and the failover time for each tier to the callers and test the failover on a schedule. [own: an untested failover is an assumption]
## Avoid
- Synchronous cross-region replication on the write path for a latency-sensitive store; each write then pays the inter-region round trip. [own: tens of milliseconds of wide-area latency lands on every write]
- Erasure-coding data that is still being rewritten: each update re-encodes stripes. [own: encoding cost repeats on every rewrite]
## Trade-offs
Asynchronous geo-copy keeps write latency flat and accepts bounded data loss at failover; synchronous copy removes the loss and adds the wide-area round trip to every write. Reverse to synchronous only for the small set of records where losing the last seconds is unacceptable.

Reversal trigger: Use synchronous cross-region copy only when the recovery point is zero and the round trip is under 50 ms; async otherwise and plan for losing up to 5 minutes. [own: 50 ms is where synchronous cross-region commit stays usable]

## Failure modes
- Replication lag grows silently. Detect with seconds of lag per region pair and an alert against the recovery point.
- Hot range overloads one node. Detect with per-range request rate against the node's median.
## Alternatives
No module in the tree provides an object store or cross-region replication; the options are methods: a managed object store with cross-region replication on the cloud account, or cluster-level replication across zones with your own storage.
