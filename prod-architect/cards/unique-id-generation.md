---
id: unique-id-generation
cite: paper:logical-physical-clocks
evidence: moderate
thresholds: derived
decision: how identifiers are generated: database sequence, block allocation, random identifier, or time-ordered identifier from several generators
tools: db-postgres
related: ordering-and-clocks, partitioning-and-rebalancing, index-and-access-path-choice, idempotency-and-retries, btree-key-width-and-height, clock-source-by-use
---
## When
Preconditions: You know how many nodes create ids, whether ids must sort by creation time, whether users or attackers see them, and the insert rate. [own: these four facts select among the options]
Scale: A sequence's counter is cheap, so the limit is the insert path of the one node that owns it, and ids per second above what that node commits need another scheme; the real trigger for another scheme is several writer nodes or a need to assign ids before reaching the database. [own: the counter is not the bottleneck, the writer is] Numeric bar: inserts above 70% of the owner node's commit rate. [own: seventy percent leaves the owner node room for bursts]
## Choose
- One writer node: a 64-bit sequence or identity column; a sequence is never rolled back, so gaps appear and gapless numbering needs a separate locked counter. [own: a sequence advances outside the transaction, so a rolled-back insert still consumes a value] [tools: db-postgres]
- Raise throughput of a sequence by letting each session preallocate a cache of values: ids stay distinct but are no longer in commit order, and unused values are lost on disconnect. [own: with a cache each session hands out its own block, so global order is lost though values stay distinct] [tools: db-postgres]
- Several writers needing small ids: block allocation, where each node takes a block of N values from the central counter and hands them out locally; the counter is touched once per N ids. [own: counter traffic falls by a factor N]
- Several writers, no ordering need: random 128-bit identifiers; version-4 UUIDs carry 122 random bits, so the collision chance for n ids is about n^2 / 2^123, roughly 10^-13 for 10^12 ids, but inserts land on random index pages. [own: birthday-bound arithmetic on the random width]
- Several writers, ordering wanted: a time-ordered identifier such as the version-7 UUID (48-bit millisecond timestamp, then counter or random bits) or a ULID; inserts then land near the right edge of the index. [own: a timestamp prefix makes new ids sort after old ones, so inserts append at the right edge of the index]
- Document-store object ids are 12 bytes: 4 of seconds-since-epoch, 5 random per process, 3 counter; they are roughly time ordered, not guaranteed ordered across processes. [own: the id holds seconds, a per-process random and a per-process counter, so within one process ids stay ordered across seconds until the counter wraps, while across processes there is no order inside the same second]
- Design your own layout with named widths: timestamp bits t in units u, node bits n, sequence bits s give 2^t x u of range, 2^n nodes and 2^s ids per node per unit; pick u and s so that peak ids per node per unit is below 2^s. [own: generic arithmetic, you supply the widths]
- Guard against the clock moving backwards: refuse to issue, or wait until the clock passes the last issued timestamp; a hybrid logical clock gives a monotonic timestamp despite skew. [cite: paper:logical-physical-clocks]
- Where ids are visible to outsiders, add a random public id next to the internal one. [own: sequential ids let outsiders enumerate records]
- If ids must respect cause and effect, use a counter that jumps to the highest value seen on any message received, node id breaking ties; per-node odd and even ranges, clock stamps and preallocated blocks give distinct ids but no causal guarantee. [cite: ddia1:ch09 §Lamport timestamps]
## Avoid
- Treating ids as proof of ordering across nodes without a bound on clock skew. [own: two nodes with skewed clocks issue ids out of real-time order]
- Two live generators sharing a node id. [own: they will issue identical ids]
## Trade-offs
Sequences are small and ordered but tie id creation to one node; random ids scale writers but touch the whole index (the working set is every leaf page, while time-ordered ids touch the recent edge); time-ordered ids balance both and trust clocks. Reverse when duplicate or out-of-order incidents occur or when ids must reveal nothing about creation time.

Reversal trigger: Move from one sequence to block allocation or time-ordered ids when inserts per second exceed what the owning node commits at 70% utilisation, or generators exceed 1. [own: 70 percent of the owner's commit rate leaves burst room]

## Failure modes
- Duplicate ids from a node-id collision. Detect with the unique-violation counter.
- A clock step back issues smaller ids. Detect with a per-node monotonicity check.
- Index bloat from random ids. Detect with index size relative to table size and insert latency growth.
## Alternatives
- Database sequences with preallocated cache, built with db-postgres.
- Document-store object ids, none in tree as a tested option; db-mongo is the module that would hold them.
- Central id service or a custom layout, none in tree.
