---
id: lsm-compaction-and-cleaning-budget
cite: paper:lsm-tree
evidence: moderate
thresholds: derived
decision: how much disk, I/O and write amplification to budget for a store that defers writes into sorted runs or log segments and reclaims space later
tools: db-clickhouse
related: btree-vs-lsm, durability-and-recovery, lsm-compaction-strategy-choice, large-value-separation-in-lsm
---
## When
Preconditions: The store is, or will be, a merge tree or a log-structured layout; you know the sustained insert rate in MB/s, the live data size, and the disk write bandwidth left after foreground traffic. [own: the three inputs fix the compaction budget below]
Scale: Above roughly 50 % of disk write bandwidth spent on background rewriting, foreground tail latency starts to depend on it. [own: assuming merge reads and writes each cost a full pass, half the bandwidth is the knee]
## Choose
- Absorb writes in a memory component and merge them into larger sorted disk runs in batches of sequential I/O, so the cost per inserted entry is shared by many entries. [cite: paper:lsm-tree]
- Budget the merge as a continuous background load: its rate must keep up with the insert rate, and the paper's cost model prices it against the extra disk arms and memory it replaces. [cite: paper:lsm-tree]
- For a log of segments, expect reclaiming space to dominate cost when the segments picked for cleaning are mostly live: the original cleaning model puts write cost near 2/(1-u), so 80 % live is 10 and 50 % live is 4. [cite: paper:design-implementation-log-structured]
- Separate hot from cold data when cleaning, and rank segments by benefit over cost with age included rather than by emptiness alone, because the file system results favoured that policy under skewed access. [cite: paper:design-implementation-log-structured]
- Hold at least 30 % free on leveled stores and at least 50 % on size-tiered ones (see lsm-compaction-strategy-choice) for merge output and cleaning scratch. [own: assuming old and new runs coexist until the merge finishes, and a 30 % margin covers a level rewritten while another is mid-merge]
- When values are far larger than keys on flash, keep values in a separate log so compaction rewrites keys and pointers only, and budget the value-log cleaner as a second background load. [cite: paper:wisckey]
- Where pages are stored as appended deltas and flushed to a log-structured store, budget two background jobs like compaction: consolidating delta chains in memory, and cleaning old regions of the log on disk; both cost write amplification and need space headroom, so size them from the update rate. [cite: paper:bw-tree]
- In a column store with a small write-optimised buffer in front of a read-optimised main store, budget the background mover that merges the buffer into the main store like a compaction job: if it falls behind, the buffer grows and queries must search it as well, so alert on buffer size and age. [cite: paper:c-store]
## Avoid
- Sizing disks to the live data size alone; merge output coexists with its inputs until the swap. [own: space needed peaks at inputs plus outputs, so disk-full arrives during compaction]
- Trusting the memory component as durable: a crash loses it unless a write-ahead log is replayed. [own: acknowledged writes live only in RAM until flushed]
- Measuring write cost only at the application: the device sees the rewrite multiplier on top. [cite: paper:design-implementation-log-structured]
## Trade-offs
More levels or segments cut write amplification and raise read cost and space overhead. A lazier cleaner lowers I/O now and leaves a bigger debt for a burst.

Reversal trigger: Increase the disk budget when free space falls under 30% or write amplification exceeds 20, and re-tune compaction when pending bytes grow for 1 hour. [own: 30 percent free space leaves room for compaction temporary files]

## Failure modes
- Compaction debt grows until writes stall. Detect with pending compaction bytes and p99 write latency against baseline.
- Disk fills mid-merge. Detect with free space below the margin as an alert, not at 100 %.
- Cleaner thrashes on uniformly hot data. Detect with bytes rewritten per byte ingested trending up.
## Alternatives
- B-tree engine with in-place updates, db-postgres: wins when reads and updates mix and the index fits in RAM.
- Merge-tree engine in db-clickhouse for analytics; a standalone LSM key-value engine is none in tree.
