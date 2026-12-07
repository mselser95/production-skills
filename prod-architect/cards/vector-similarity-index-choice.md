---
id: vector-similarity-index-choice
cite: ddia2:ch04
edition: 2e
evidence: anecdotal
thresholds: derived
decision: whether nearest-neighbour search over embeddings uses an exact scan, an approximate index inside the main database, or a separate service
tools: db-postgres
related: search-index-vs-database, index-and-access-path-choice, cache-sizing-and-admission
---
## When
Preconditions: You know the vector count, the dimension, the recall target (share of true neighbours returned) and the filter predicates combined with the search. [own: intake checklist, a judgement call of this card]
Scale: Exact scan is acceptable under about 100000 vectors of 768 dimensions at 50 ms; above 1 million, an approximate index is needed. [own: planning figures, hardware dependent, a judgement call of this card]
## Choose
- Start with an exact scan in the main database; it gives 100% recall and no index to maintain. [own: simplest first, a judgement call of this card] [tools: db-postgres]
- Between 100000 and about 10 million vectors, add a graph-based approximate index in the same store, tuned for a recall of 95% at your latency budget. [own: planning band, a judgement call of this card] [tools: db-postgres]
- Compute memory: vectors times dimension times 4 bytes, plus 30 to 100% for the graph; keep it in RAM, as disk-resident graphs raise latency by 5 to 20 times. [own: arithmetic plus planning range, a judgement call of this card]
- Evaluate recall against an exact scan on a held-out sample before launch and after each parameter change. [own: recall validation, a judgement call of this card]
- Filtered search: filter first when the filter keeps under 5% of rows, search first otherwise. [own: planning threshold, a judgement call of this card]
- Move to a separate service above about 50 million vectors or when index builds block writes for over 10 minutes. [own: split triggers, a judgement call of this card]
## Avoid
- Judging an index by latency alone without recall. [own: silent quality loss, a judgement call of this card]
- Rebuilding the index in place on the serving node. [own: availability, a judgement call of this card]
- Mixing embeddings from different models in one index. [own: incomparable spaces, a judgement call of this card]
## Trade-offs
Approximate indexes trade recall for speed and cost memory and build time. A second service adds a sync pipeline and consistency lag. Reverse when recall drops below target after growth or when the sync lag exceeds the freshness budget.
## Failure modes
- Recall drifts as data grows. Detect with a nightly recall probe against exact search.
- Memory pressure evicts the index. Detect with page-fault rate and p99 jump.
- Embedding model change leaves stale vectors. Detect with model version per row and a count of mismatches.
## Alternatives
- Exact scan with an extension in db-postgres.
- Keyword search for term queries, see search-index-vs-database; none in tree as a module.
- Separate vector service: none in tree.
