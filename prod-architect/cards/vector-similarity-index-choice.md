---
id: vector-similarity-index-choice
cite: paper:designing-access-methods
evidence: anecdotal
thresholds: derived
decision: whether nearest-neighbour search over embeddings uses an exact scan, an approximate index (graph, partition or quantised) and how much memory it may take
tools: none
related: search-index-vs-database, index-and-access-path-choice, cache-sizing-and-admission
---
## When
Preconditions: You know the vector count n, the dimension d, the recall target (share of true neighbours returned), the filter predicates combined with the search, and the update rate of the vectors. [own: n and d fix memory and scan cost, recall and updates fix the index family]
Scale: An exact scan reads n x d x 4 bytes (single precision) at memory bandwidth B: 100000 vectors of 768 dimensions is 307 MB, about 30 ms at 10 GB/s on one core, and cost grows linearly in n. [own: arithmetic, B is an assumed figure to replace with a measurement]
## Choose
- Start with an exact scan: full recall, no index, no build. Leave it when n x d x 4 / B exceeds your latency budget, adding cores first since scans parallelise. [own: the trigger follows from the scan formula]
- Memory per vector at d = 768, single precision is 3072 bytes. A graph index with M links per node adds about 2 x M x 4 bytes (M = 16: about 128 bytes, 4%; M = 32: about 256 bytes, 8%); the near-doubling seen in practice comes from implementations that copy the vectors into the index while the table keeps its own copy. [own: arithmetic on layer-zero link counts, check your implementation for duplicate storage]
- Partition (inverted-file) indexes keep vectors plus one centroid table; they cost little memory, build fast, and trade recall for the number of partitions probed per query: raise the probe count until recall on your validation set meets the target. [own: recall rises with probes and so does latency]
- Quantisation shrinks the vectors: 8-bit scalar codes are 4 times smaller (768 bytes), product quantisation with m one-byte codes needs m bytes per vector (96 bytes is 32 times smaller), binary codes need d / 8 bytes (96 bytes); each loses recall, usually recovered by re-ranking a short candidate list with the full vectors. [own: byte arithmetic, recall loss must be measured on your data]
- When the vectors do not fit in memory, keep compressed codes in memory and full vectors on SSD, accepting more latency per query. [own: capacity forces a disk tier]
- Filtered search: if a filter keeps fraction s of rows and s x n x d x 4 / B fits the budget, filter first and scan exactly; otherwise search with an enlarged candidate list and post-filter, because a restrictive filter applied after a graph search can return fewer than k results. [own: the cost formula chooses the order]
- Evaluate recall against an exact scan on a held-out sample before launch and after each parameter or data-volume change. [own: recall is invisible to latency monitoring]
## Avoid
- Judging an index by latency alone without recall. [own: a fast index can silently return the wrong neighbours]
- Rebuilding the index in place on the serving node. [own: the build competes with serving for memory and CPU]
- Mixing embeddings from different models in one index. [own: distances between different embedding spaces carry no meaning]
## Trade-offs
Every approximate index trades among recall, query time and memory (and update cost), the same three-way tension as other access methods; you buy two by paying the third. A separate service adds a sync pipeline and consistency lag; move there when the index memory exceeds one node or builds block writes beyond your maintenance window. Reverse to exact scan when n falls or the budget loosens.

Reversal trigger: Use an exact scan under 100000 vectors; use an approximate index above that and re-check recall when it drops under 95% at the target latency. [own: 100000 vectors scan exactly in milliseconds]

## Failure modes
- Recall drifts as data grows. Detect with a nightly recall probe against exact search.
- Memory pressure evicts index pages. Detect with page-fault rate and a p99 jump.
- Embedding model change leaves stale vectors. Detect with model version per row and a count of mismatches.
## Alternatives
- Exact scan in plain SQL over arrays in db-postgres: workable only at the small end of the scale line; the module installs no vector extension (only statement statistics), so approximate indexes are no module yet.
- Keyword search for term queries, see search-index-vs-database; none in tree as a module.
- Separate vector service: none in tree.
