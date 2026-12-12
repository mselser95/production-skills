---
id: read-from-any-chain-replica
cite: paper:craq
evidence: moderate
thresholds: derived
decision: in a chain-replicated store, whether reads go only to the tail, to any node with a commit check, or to any node with relaxed consistency
tools: none
related: leader-failover-and-sync-replication, leader-follower-read-consistency, linearizability-scope-and-verification, hot-key-and-skew-mitigation
---
## When
Preconditions: Data is replicated down an ordered chain where writes enter at the head and commit at the tail, reads dominate writes per key, and you can measure the write rate per key and the chain length. [own: the read to write ratio is the deciding input]
Scale: With a chain of 5 nodes and tail-only reads, 4 of the 5 nodes serve no reads; any-node reads can use all 5. [own: 5 nodes with 1 serving reads leaves 4 idle]
## Choose
- Serve reads at the tail only when the simplest protocol matters more than read throughput, or when per-key version bookkeeping on every node is unwanted. [own: the choice is simplicity versus read throughput]
- For read-mostly keys, let every node answer: a node holding only the committed version returns it at once, and a node holding a newer uncommitted version asks the tail which version is committed and returns that one, so reads stay strongly consistent. [cite: paper:craq]
- Mark each stored version clean when the tail's acknowledgement has passed back up the chain and dirty before then, and drop older versions once a newer one is clean. [cite: paper:craq]
- Allow a relaxed read mode, returning the newest local version with an age or version-count bound, for callers who can accept bounded inconsistency in return for never contacting the tail. [cite: paper:craq]
- In a chain across datacenters, read from the node in the local datacenter and send only the version query across the wide area. [cite: paper:craq]
- Track the dirty-read share and the version-query rate at the tail as the capacity signal of the tail, sizing the tail for version queries as well as writes. [own: each dirty read adds one lightweight query at the tail, so the share maps to tail load]
## Avoid
- Sizing the tail for writes only once reads go to every node: dirty reads send a version query to the tail, and a tail sized for writes alone can saturate under bursts. [own: queries add tail load though each is small]
- Serving the relaxed mode to callers that need to read their own writes without a version check. [own: a local node may still hold the old version]
## Trade-offs
Any-node reads scale read throughput with chain length; they cost version bookkeeping per key and tail load on write-heavy keys. Reverse to tail-only when the version-query load at the tail, not its read load, is the measured limit and a larger tail cannot be provisioned.

Reversal trigger: Read from any node only when clean-read ratio exceeds 90%; return to tail reads when version queries to the tail exceed 20% of reads. [own: 90 percent clean reads keep tail queries rare]

## Failure modes
- Tail overloaded by version queries. Detect with the version-query rate per second at the tail and the dirty-read share.
- Stale reads past the stated bound. Detect with the age of the returned version against the bound, sampled.
- Chain reconfiguration drops a node. Detect with membership change count and write latency during reconfiguration.
## Alternatives
- Leader with followers and read routing as decided in leader-follower-read-consistency, a PostgreSQL technique (the db-postgres module ships one server and no replication topology).
- Quorum reads in db-cassandra, which trade the chain order for tunable levels.
