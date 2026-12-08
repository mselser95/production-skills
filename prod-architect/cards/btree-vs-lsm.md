---
id: btree-vs-lsm
cite: paper:designing-access-methods
evidence: moderate
thresholds: derived
decision: whether the storage engine for a workload is a B-tree or a log-structured merge store
tools: db-postgres
related: durability-and-recovery, partitioning-and-rebalancing, btree-key-width-and-height, index-and-access-path-choice, lsm-compaction-and-cleaning-budget, lsm-compaction-strategy-choice, search-index-vs-database, large-value-separation-in-lsm
---
## When
Preconditions: You know the read to write ratio, point-read versus range-scan mix, share of updates to existing keys, and whether the index working set fits in RAM. [own: the profile checklist is ours]
Scale: The switch to consider is random-key writes whose index working set exceeds RAM, not a raw write rate; a B-tree engine on good storage sustains far more than most services need. [own: reasoning from access patterns, no source figure]
## Choose
- Default to a B-tree engine for mixed OLTP with point lookups and range scans: reads touch a small, predictable page count. [cite: paper:ubiquitous-b-tree] [cite: paper:btree-large-ordered-indices] [tools: db-postgres]
- Pick a log-structured merge engine when writes dominate, can be batched into sorted runs, and merging in the background is acceptable. No such module exists in the tree. [cite: paper:lsm-tree] [cite: paper:bigtable]
- Treat the choice as a three-way trade between read cost, update cost and space; improving two worsens the third. [cite: paper:designing-access-methods]
- On a merge store, add a probabilistic membership filter per run so point reads skip runs that cannot hold the key. [cite: paper:space-time-trade-offs] [cite: paper:bigtable]
- On a B-tree, cut size and page splits with fill factor, duplicate-key compaction in the index and ordered inserts. [cite: paper:modern-b-tree-techniques] [tools: db-postgres]
- Reverse to a B-tree when read latency tails or compaction debt cost more than the write savings. [own: reversal rule from operating practice]
- On a many-core server where page latches or lock waits on hot pages show up as a measured share of CPU, consider a latch-free B-tree: logical page ids resolve to physical locations through a table changed by compare-and-swap, and each update prepends a small delta to the page's chain instead of rewriting the page, with chains consolidated past a length limit. Reads then walk the chain, so cap its length; stay with an ordinary B-tree when latch contention is not measured. [cite: paper:bw-tree]
- For a B-tree whose index working set exceeds memory, choose the buffer-pool replacement policy for the mix of point lookups and range scans: a policy that separates once-seen pages from repeatedly used ones keeps the upper index levels resident while scans pass through. Plain LRU is enough only when the access pattern is steady and has no scans. [cite: paper:arc-self-tuning-cache]
- Upper index pages are reused after few other pages are touched while leaf pages of a scan have a long reuse distance, so a reuse-distance policy keeps the upper levels without a hand-tuned pinned region; check the buffer hit ratio of internal pages before and after changing the policy. [cite: paper:lirs-replacement-policy]
## Avoid
- Choosing from benchmark headlines without your key size, value size and update ratio. [own: benchmarks rarely transfer across workloads]
- Running a merge store near disk-full: merging needs headroom. [own: operating practice from past incidents]
- Assuming log-structured layout speeds reads: it targets writes, with reads served mostly from cache. [cite: paper:design-implementation-log-structured]
## Trade-offs
B-trees give steady read latency and in-place updates but amplify small random writes and fragment. Merge stores give write throughput but amplify writes in compaction, read from several runs, and tie tail latency to background work.
## Failure modes
- Compaction falls behind. Detect it with pending compaction bytes rising for 10 minutes. [own: alert window is our heuristic]
- B-tree bloat. Detect it with index size to row count ratio above 30 percent over baseline. [own: threshold is our heuristic]
- Write stalls. Detect it with p99 write latency against baseline.
## Alternatives
- B-tree relational engine, in db-postgres.
- Merge-tree engine; none in tree.
