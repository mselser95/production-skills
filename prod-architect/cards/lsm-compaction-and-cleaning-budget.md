---
id: lsm-compaction-and-cleaning-budget
cite: paper:lsm-tree
evidence: moderate
thresholds: derived
decision: how much disk, I/O and write amplification to budget for a store that defers writes into sorted runs or log segments and reclaims space later
tools: db-postgres
related: btree-vs-lsm, durability-and-recovery
---
## When
Preconditions: The store is, or will be, a merge tree or a log-structured layout; you know the sustained insert rate in MB/s, the live data size, and the disk write bandwidth left after foreground traffic. [own: the three inputs fix the compaction budget below]
Scale: Above roughly 50 % of disk write bandwidth spent on background rewriting, foreground tail latency starts to depend on it. [own: assuming merge reads and writes each cost a full pass, half the bandwidth is the knee]
## Choose
- Absorb writes in a memory component and merge them into larger sorted disk runs in batches of sequential I/O, so the cost per inserted entry is shared by many entries. [cite: paper:lsm-tree]
- Budget the merge as a continuous background load: its rate must keep up with the insert rate, and the paper's cost model prices it against the extra disk arms and memory it replaces. [cite: paper:lsm-tree]
- For a log of segments, expect reclaiming space to dominate cost when the segments picked for cleaning are mostly live: the original cleaning model puts write cost near 2/(1-u), so 80 % live is 10 and 50 % live is 4. [cite: paper:design-implementation-log-structured]
- Separate hot from cold data when cleaning, and rank segments by benefit over cost with age included rather than by emptiness alone, because the file system results favoured that policy under skewed access. [cite: paper:design-implementation-log-structured]
- Keep the read side of the merge store cheap with page-level economies the B-tree literature catalogues: prefix and suffix truncation of keys and fence keys. [cite: paper:modern-b-tree-techniques] [tools: db-postgres]
- Hold at least 30 % of the volume free for merge output and cleaning scratch. [own: assuming old and new runs coexist until the merge finishes, and a 30 % margin covers a level rewritten while another is mid-merge]
## Avoid
- Sizing disks to the live data size alone; merge output coexists with its inputs until the swap. [own: space needed peaks at inputs plus outputs, so disk-full arrives during compaction]
- Trusting the memory component as durable: a crash loses it unless a write-ahead log is replayed. [own: acknowledged writes live only in RAM until flushed]
- Measuring write cost only at the application: the device sees the rewrite multiplier on top. [cite: paper:design-implementation-log-structured]
## Trade-offs
More levels or segments cut write amplification and raise read cost and space overhead. A lazier cleaner lowers I/O now and leaves a bigger debt for a burst.
## Failure modes
- Compaction debt grows until writes stall. Detect with pending compaction bytes and p99 write latency against baseline.
- Disk fills mid-merge. Detect with free space below the margin as an alert, not at 100 %.
- Cleaner thrashes on uniformly hot data. Detect with bytes rewritten per byte ingested trending up.
## Alternatives
- B-tree engine with in-place updates, db-postgres: wins when reads and updates mix and the index fits in RAM.
- Merge-tree store: none in tree.
