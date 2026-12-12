---
id: large-value-separation-in-lsm
cite: paper:wisckey
evidence: moderate
thresholds: derived
decision: whether an LSM store keeps values inside its sorted files or moves large values to a separate log and keeps only key plus pointer in the tree
tools: none
related: lsm-compaction-strategy-choice, btree-vs-lsm, lsm-compaction-and-cleaning-budget, blob-and-object-storage
---
## When
Preconditions: The store is an LSM tree on flash, values are much larger than keys and written once or updated rarely, write amplification from compaction is the measured bottleneck, and you know the value size distribution and the share of range scans. [own: value size and scan share decide the trade]
Scale: A 16-byte key with a 4096-byte value rewritten at each of 10 compaction levels moves 4096 x 10 = 40960 bytes of value per user write unless values are separated. [own: 4096 x 10 = 40960 bytes, assuming 10 levels each rewriting the value once]
## Choose
- Keep keys and small values in the tree and append values above a size threshold to a separate value log, storing only a pointer in the tree, so compaction rewrites keys and pointers and not the bulk of the data. [cite: paper:wisckey]
- Use it on flash, where many parallel random reads are cheap, and fetch values for a range scan with several reads in flight at once to recover scan speed. [cite: paper:wisckey]
- Reclaim value-log space with a background cleaner that reads the log from its oldest end, asks the tree whether each value is still referenced, and re-appends only live ones. [cite: paper:wisckey]
- Write the value to the log before the key and pointer enter the tree, so a crash leaves at worst an unreferenced value that the cleaner removes. [cite: paper:wisckey]
- Set the threshold from your own size histogram: separate above the size where the pointer plus one extra read costs less than rewriting the value across levels, starting near 1 KB. [own: assuming 1 KB as a starting point, tuned from the measured write amplification]
## Avoid
- Separating values on spinning disks with scan-heavy reads: every value becomes a random seek. [own: seek time dominates once the sequential layout is gone]
- Separating tiny values: the pointer and the extra read cost more than the compaction saved. [own: the saving scales with value size]
## Trade-offs
Lower write amplification and a smaller tree that caches better, against a second read per point lookup, harder range scans, and a cleaner to run and monitor. Reverse to inline values when the cleaner falls behind or scans dominate.

Reversal trigger: Separate values when they exceed about 1 KB and write amplification passes 10; stay inline for small values or scan-heavy reads. [own: 1 KB is where value copying in compaction outweighs pointer lookups]

## Failure modes
- Value log grows without bound. Detect with value-log size over live bytes and cleaner lag.
- Scan latency regresses after enabling it. Detect with scan latency percentiles against the value size histogram.
- Cleaner steals disk bandwidth from foreground writes. Detect with write latency during cleaner activity.
## Alternatives
- db-postgres stores large values out of line in a side table, which separates them at the row level.
- Keep bytes outside the database as in blob-and-object-storage, none in tree for an embedded LSM with separation.
