---
id: unique-id-generation
cite: paper:logical-physical-clocks
evidence: moderate
thresholds: derived
decision: how identifiers are generated: database sequence, random identifier, or time-ordered identifier from a distributed generator
tools: db-postgres, db-mongo
related: ordering-and-clocks, partitioning-and-rebalancing, index-and-access-path-choice, idempotency-and-retries
---
## When
Preconditions: You know how many writers create ids, whether ids must sort by creation time, whether they are shown to users, and the insert rate per second. [own: intake checklist, a judgement call of this card]
Scale: A single database sequence is fine up to a few thousand inserts per second; above that or with several writer nodes, generate ids in the application. [own: planning threshold, a judgement call of this card]
## Choose
- One writer node: a sequence or identity column, 64 bits; compact and index friendly. [own: simplest, a judgement call of this card] [tools: db-postgres]
- Many writers, no ordering need: 128-bit random identifiers; collision probability negligible but index inserts scatter. [own: tradeoff, a judgement call of this card] [tools: db-mongo]
- Many writers, ordering wanted: time-prefixed ids (timestamp then random or counter) to keep index inserts append-like. [cite: paper:logical-physical-clocks] [tools: db-postgres]
- Generator layout of 41 bits milliseconds, 10 bits node, 12 bits sequence gives 4096 ids per node per millisecond for 69 years. [own: arithmetic of the layout, a judgement call of this card]
- Guard against clock moving backwards: refuse to issue or wait until the clock catches up. [own: monotonic rule, a judgement call of this card]
- Never expose sequential ids publicly when guessing is a risk; add a random public id. [own: enumeration rule, a judgement call of this card]
## Avoid
- Using ids as proof of ordering across nodes without a bound on clock skew. [own: skew, a judgement call of this card]
- Reusing node ids across two live generators. [own: duplicates, a judgement call of this card]
## Trade-offs
Sequences are small and ordered but need a central writer; random ids scale writes but fragment indexes (often 2 to 3 times slower inserts at large size, own estimate); time-ordered ids balance both and trust clocks. Reverse when duplicate or out-of-order id incidents occur.
## Failure modes
- Duplicate ids after node id collision. Detect with unique constraint violation counter.
- Clock step back issues smaller ids. Detect with id monotonicity check per node.
- Index bloat from random ids. Detect with index size over table size ratio.
## Alternatives
- Database sequences, built with db-postgres.
- Document store native object ids, built with db-mongo.
- Central id service: none in tree.
