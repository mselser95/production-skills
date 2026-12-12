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
Scale: The switch to consider is random-key writes whose index working set exceeds RAM, not a raw write rate; a B-tree engine on good storage sustains far more than most services need. [own: reasoning from access patterns, no source figure] Numeric bar: index working set above 1 times RAM with buffer hit ratio under 95%. [own: a 95 percent hit ratio marks where index misses reach the tail]
## Choose
- Default to a B-tree engine for mixed OLTP with point lookups and range scans: reads touch a small, predictable page count. [cite: paper:ubiquitous-b-tree] [cite: paper:btree-large-ordered-indices] [tools: db-postgres]
- Pick a log-structured merge engine when writes dominate, can be batched into sorted runs, and merging in the background is acceptable. No such module exists in the tree. [cite: paper:lsm-tree] [cite: paper:bigtable]
- Treat the choice as a three-way trade between read cost, update cost and space; improving two worsens the third. [cite: paper:designing-access-methods]
- On a merge store, add a probabilistic membership filter per run so point reads skip runs that cannot hold the key. [cite: paper:space-time-trade-offs] [cite: paper:bigtable]
- On a B-tree, cut size and page splits with fill factor, duplicate-key compaction in the index and ordered inserts. [cite: paper:modern-b-tree-techniques] [tools: db-postgres]
- Reverse to a B-tree when read latency tails or compaction debt cost more than the write savings. [own: reversal rule from operating practice]
- On a many-core server where page latches or lock waits on hot pages show up as a measured share of CPU, consider a latch-free B-tree: logical page ids resolve to physical locations through a table changed by compare-and-swap, and each update prepends a small delta to the page's chain instead of rewriting the page, with chains consolidated past a length limit. Reads then walk the chain, so cap its length; stay with an ordinary B-tree when latch contention is not measured. [cite: paper:bw-tree]
## Avoid
- Choosing from benchmark headlines without your key size, value size and update ratio. [own: benchmarks rarely transfer across workloads]
- Running a merge store near disk-full: merging needs headroom. [own: operating practice from past incidents]
- Assuming log-structured layout speeds reads: it targets writes, with reads served mostly from cache. [cite: paper:design-implementation-log-structured]
## Trade-offs
B-trees give steady read latency and in-place updates but amplify small random writes and fragment. Merge stores give write throughput but amplify writes in compaction, read from several runs, and tie tail latency to background work.

Reversal trigger: Move to an LSM store when random-key writes push the index past RAM and buffer hit ratio drops under 95%; return to a B-tree when compaction debt makes p99 reads exceed twice the p50. [own: a 95 percent buffer hit ratio is where misses begin to show in p99]

## Failure modes
- Compaction falls behind. Detect it with pending compaction bytes rising for 10 minutes. [own: alert window is our heuristic]
- B-tree bloat. Detect it with index size to row count ratio above 30 percent over baseline. [own: threshold is our heuristic]
- Write stalls. Detect it with p99 write latency against baseline.
## Alternatives
- B-tree relational engine, in db-postgres.
- Merge-tree engine; none in tree.
