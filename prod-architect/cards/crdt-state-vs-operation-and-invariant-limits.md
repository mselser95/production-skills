---
id: crdt-state-vs-operation-and-invariant-limits
cite: paper:comprehensive-study-convergent-commutative
evidence: strong
thresholds: derived
decision: whether replicated data converges by merging states or by shipping operations, and which rules it can never enforce without coordination
tools: db-cassandra
related: conflict-resolution-multi-writer, local-first-client-data, partition-behavior-per-operation, coordination-free-lattice-store
---
## When
Preconditions: Several replicas accept writes independently (offline clients, multi-region), and every concurrent pair of updates has a defined merge that is commutative, associative and idempotent (state-based), or operations that commute under exactly-once causal delivery (operation-based). [own: these laws are what make order and duplicates harmless]
Scale: More than 2 writable replicas where a cross-replica round trip per write is unaffordable, and metadata per element stays small against the payload. [own: tombstones and version vectors grow with replica count and deletes]
## Choose
- Pick state-based types (merge whole states) when the channel may lose, duplicate or reorder messages and the state is small; the merge function must be a join on a partial order. [cite: paper:comprehensive-study-convergent-commutative]
- Pick operation-based types when states are large and the channel gives exactly-once, causally ordered delivery; operations must commute when concurrent. [cite: paper:comprehensive-study-convergent-commutative]
- Choose the set flavour by what a concurrent add and remove should mean (add wins or remove wins), and write that down as the product rule. [cite: paper:comprehensive-study-convergent-commutative]
- Prune tombstones and old version-vector entries only after every replica has acknowledged the removal, with a membership list you control. [own: pruning early resurrects deleted items]
- Put a bounded-quantity rule (stock above zero, unique name, balance floor) behind a single owner or a reservation scheme, and keep the CRDT for the parts without such a rule. [own: concurrent decrements can each look valid and jointly break the floor]
- Build richer values by composing simple lattices (a map from keys to lattice values merged key by key), so one merge rule covers the whole structure. [cite: paper:anna]
## Avoid
- A counter type for inventory that must not go negative; every replica can approve the last unit at once. [own: local checks cannot see the other replicas' writes]
- Treating convergence as correctness: replicas can converge to a state the business never wanted, for example a merged text that is syntactically valid and semantically wrong. [own: merge laws guarantee agreement, not intent]
## Trade-offs
No coordination on the write path gives availability under partition and low latency, and costs metadata growth, a restricted data model and no invariants over several items. Reverse to a single writer or consensus when an invariant over more than one element must hold at write time.

Reversal trigger: Ship operations instead of states when state size exceeds 1 MB per merge or merge cost passes 10 ms; add coordination for any invariant such as a bound or unique key. [own: 10 ms per merge is the budget of a single replication step]

## Failure modes
- Metadata growth. Detect with encoded size per object and tombstone share, alerting on a rising trend.
- Divergence from a merge that is not actually commutative. Detect with a property test comparing merge in both orders, and replica checksum comparison.
## Alternatives
- Single owner per key, see conflict-resolution-multi-writer, stored in db-cassandra with lightweight transactions for the guarded rules.
- Last-writer-wins registers (timestamp decides) in db-cassandra for fields where losing a concurrent write is acceptable.
