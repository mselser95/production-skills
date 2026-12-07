---
id: lsm-compaction-strategy-choice
cite: ddia2:ch04
edition: 2e
evidence: moderate
thresholds: derived
decision: how an LSM-based store merges its sorted files, trading write amplification against read cost and space
tools:
related: btree-vs-lsm, hot-key-and-skew-mitigation
---
## When
Preconditions: You run (or are choosing) a store that writes a log, buffers in memory and flushes sorted immutable files, and you can read its pending compaction bytes and files per read. [own: both gauges are needed to judge any strategy]
Scale: Strategy matters once sustained writes keep the store merging more than half of the time; below that, defaults are enough. [own: below it the merge backlog never builds up]
## Choose
- Use size-tiered merging when writes dominate and reads are point lookups served by per-file filters; it rewrites each byte fewer times. [cite: ddia2:ch04]
- Use leveled merging when reads or space matter more, accepting a higher rewrite cost per byte written. [cite: ddia2:ch04]
- Acknowledge a write once it is in the commit log and the memory buffer; the sorted files are flushed later, so recovery replays the log tail. [cite: paper:cassandra]
- Rely on a membership filter per file so a read for an absent key skips files, as the Cassandra store does. [cite: paper:cassandra]
- Reserve disk headroom of about half the data size for merges on size-tiered stores. [own: a merge of the largest tier briefly holds both inputs and the output]
- Choose which files to merge by weighing space reclaimed against how long the data has stayed unchanged, not emptiest first, and keep rarely rewritten data apart from hot data, as the log-structured file system cleaner does. [cite: paper:design-implementation-log-structured]
## Avoid
- Switching strategy on a full-size table without a rewrite budget: the change reorganizes all files at once. [own: the store must rewrite every file into the new layout]
- Reading merge speed off the write rate alone, without the read file count. [own: a fast flush rate with slow merges raises files per read]
## Trade-offs
Fewer rewrites mean more files per read and more space; more rewrites mean steady reads and less space but write-heavy disks.
## Failure modes
- Compaction debt. Detect it with pending compaction bytes rising over a day and files per read climbing.
- Disk filling during a merge. Detect it with free disk space falling under the largest tier size during a merge.
## Alternatives
- Merge-tree engine in db-clickhouse for analytics.
- B-tree engine in db-postgres when update-in-place suits.
- Standalone LSM key-value engine; none in tree.
