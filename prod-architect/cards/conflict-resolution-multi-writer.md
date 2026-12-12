---
id: conflict-resolution-multi-writer
cite: paper:comprehensive-study-convergent-commutative
evidence: moderate
thresholds: derived
decision: how to avoid or resolve concurrent writes to the same data from several writers
tools: db-postgres, db-mongo
related: leaderless-quorum-stores, ordering-and-clocks, multi-region-write-topology, disconnected-writes-and-merge-procedures, local-first-client-data, clock-source-by-use, read-repair-and-anti-entropy-cadence, multi-leader-replication-topology, crdt-state-vs-operation-and-invariant-limits
---
## When
Preconditions: More than one site or client may update the same record without coordinating first, and you can say what a correct merge of two concurrent updates means for that record. [own: a defined merge is the checkable precondition]
Scale: Applies when write regions exceed one or when offline clients exist; conflicts per day above zero need a policy. [own: planning threshold chosen by this card] Numeric bar: 2 or more write regions, or over 0 conflicts per day. [own: any recorded conflict proves the policy is exercised]
## Choose
- When each device holds the primary copy and syncs later, merge with convergent data types and send only invariant-bearing operations through a server. [cite: paper:local-first-software]
- Avoid concurrent writers first: give each record one home region or one owner, and route writes there. [own: removing the conflict beats merging it] [tools: db-postgres]
- If concurrent writes are unavoidable and the data fits a counter, set, register or sequence, use a convergent replicated data type whose merge is defined and order-insensitive. [cite: paper:comprehensive-study-convergent-commutative]
- Where you need to detect true concurrency per key, use version vectors, preferring dotted versions to keep metadata bounded and avoid false siblings. [cite: paper:dotted-version-vectors]
- Where the merge is business logic, return all concurrent versions and merge in application code, then write the result back with the version context. [cite: paper:dynamo]
- Do not expect convergent types to keep invariants such as balance at or above zero or uniqueness; those need a single owner or coordination. [own: convergence guarantees equal state, not constraint preservation]
- Make every merge function associative, commutative and idempotent, and test it with randomized orderings. [own: these three properties are what convergence needs]
- Before choosing timestamp-wins, check the data survives three faults: a writer with a lagging clock silently losing to older data, two writes in quick sequence looking identical to concurrent ones, and equal stamps needing a tiebreaker that can itself invert cause and effect. [cite: ddia1:ch08 §Timestamps for ordering events]
- Classify every pair of versions by their vectors before merging: when one dominates, keep it and discard the other as stale, and treat only incomparable pairs as true conflicts for the merge rule; treating every pair as a conflict forces needless merges, and comparing timestamps instead silently drops one of two truly concurrent writes. [cite: paper:vector-timestamps-fidge] [cite: paper:virtual-time-global-states-mattern]
## Avoid
- Last-write-wins on data where both writes matter; Dynamo lists it only as one reconciliation option. [own: the Dynamo paper does not endorse it for such data]
- A CRDT chosen only because it exists, when a single owner would remove the conflict. [own: simpler ownership is cheaper to operate]
- Merging without keeping enough causal metadata to tell concurrent from ordered writes. [cite: paper:dotted-version-vectors]
- Relying on conflict resolution to keep a multi-row business write atomic: merging runs per row or document, so rows written together can settle on different winners; put rows that must agree into one document or under one owner. [cite: ddia1:ch05]

## Trade-offs
Reverse when conflicts become frequent enough that merge code dominates maintenance: move the record to a single owner.
Ownership is simplest but raises cross-region write latency. CRDTs give convergence without coordination but limit the data model and carry metadata that grows until pruned. Application merge is the most flexible and the most error-prone.

Reversal trigger: Move a record to a single owner when conflicts exceed 100 per day or merge code exceeds 20% of the module's lines; keep merge policies below that. [own: 100 conflicts a day is more than a person can review]

## Failure modes
- Replicas that never converge. Detect with a periodic digest comparison across replicas.
- Metadata or tombstone growth. Detect with a per-record metadata size histogram and a garbage-collection lag gauge.
- Merge that resurrects deleted data. Detect with a test that interleaves delete and update, and a count of reappearing keys.
## Alternatives
- Single-writer ownership per record in a relational store, built with db-postgres.
- Document store with a designated primary per shard, built with db-mongo.
- Operational transformation for collaborative text; none in tree.
