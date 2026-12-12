---
id: causal-consistency-across-regions
cite: paper:cops
evidence: moderate
thresholds: derived
decision: whether geo-replicated data that every region may write should be causally consistent, which keeps local-latency writes but makes a reply never appear before the post it answers
tools: db-postgres
related: consistency-model-choice, multi-region-write-topology, partition-mode-and-recovery, multi-leader-replication-topology, per-record-mastership-and-migration
---
## When
Preconditions: Every region must accept writes locally with no cross-region wait, and the visible anomalies users complain about are ordering ones (a reply before its post, an access change applied after the content it was meant to hide). [own: causal order fixes exactly that class]
Scale: Pays off when the cross-region round trip exceeds about 50 ms and writes come from at least 2 regions; with one writing region, a single leader already gives causal order for free. [own: one ordering point is trivially causal]
## Choose
- Make a write visible in a remote region only after everything it depends on is visible there, and have each write carry the identities of the writes it depends on. [cite: paper:cops]
- Record only the nearest dependencies of a write, since older ones are implied transitively, to keep the metadata small. [cite: paper:cops]
- Resolve concurrent writes to one key with a rule that converges on every replica, so the model is causal plus convergent rather than causal with permanent divergence. [cite: paper:cops]
- When a page reads several keys that must agree with each other, use a read-only transaction that returns a causally consistent cut rather than independent reads. [cite: paper:cops]
- Put the access-control change and the content it guards in one causal chain, so a region cannot show content to someone just removed from the audience. [own: the dependency makes the removal visible first]
- If a single region holds the writes for each user, use per-user home regions instead; causal machinery is then unnecessary. [own: the home region orders that user's writes alone] [tools: db-postgres]
## Avoid
- Expecting causal consistency to protect invariants like unique usernames or non-negative balances; it orders effects, it does not prevent two regions from both accepting conflicting writes. [own: concurrent writes stay concurrent under causality]
- Tracking dependencies implicitly through wall-clock timestamps; clock skew can place an effect before its cause. [own: skew larger than the gap between causal writes reorders them]
- Dependency checks that wait without a bound when a region is partitioned; make the wait visible as replication lag instead of hanging client reads. [own: remote visibility waits, local reads should not]
## Trade-offs
You keep local write latency and availability during partitions, and you remove the most confusing ordering anomalies. You pay with per-write dependency metadata, delayed remote visibility when a dependency is slow to arrive, and a store that few off-the-shelf systems implement end to end. Reverse toward a consensus-replicated store when any cross-region invariant appears; reverse toward home regions when each record's writes come from one place.

Reversal trigger: Fall back to single-region writes when dependency metadata exceeds 10% of write size or remote visibility delay p99 passes 2 s on a healthy link. [own: a tenth of write size in metadata doubles network cost for small writes]

## Failure modes
- A missing dependency holds back a whole chain of writes in one region. Detect with remote visibility lag percentiles and the count of writes waiting on dependencies.
- Dependency metadata grows with long-lived sessions. Detect with bytes of metadata per write.
- Concurrent writes resolved differently in two regions after a rule change. Detect with a periodic cross-region digest comparison per key range.
## Alternatives
- Home-region writes with read replicas, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): wins when each record has one writing region.
- Globally consensus-replicated database: none in tree; wins when an invariant spans regions.
- Plain eventual consistency with last-writer-wins: none in tree; wins only for data where order and loss do not matter.
