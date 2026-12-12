---
id: derived-data-reconciliation-audit
cite: paper:end-end-arguments-system
evidence: moderate
thresholds: derived
decision: how a team proves a derived copy (search index, cache, warehouse table, read model) still matches its source, instead of trusting the pipeline between them
tools: db-postgres, broker-kafka
related: derived-data-and-reprocessing, change-data-capture, lambda-vs-kappa-reprocessing, data-contract-ownership-and-quality
---
## When
Preconditions: Every derived store has a source of truth and a key that identifies the same record on both sides, plus a cheap way to compute a digest per key range on each side. [own: without a shared key the comparison cannot start]
Scale: Comparing 100 million rows by key ranges of 10000 means 10000 digest pairs, which is far cheaper than moving 100 million rows. [own: 100000000 divided by 10000 gives the digest count]
## Choose
- Run the check at the ends, from source to derived store, as its own job: the pipeline's own acks only prove each stage did its part, not that the result is right. [cite: paper:end-end-arguments-system]
- Compare per key range: hash the rows of a range on both sides and drill into ranges that differ, down to the keys. [own: hierarchical digests find the difference in few reads]
- Compare as of a position: take the source at a snapshot and the derived side after it has applied that position, or ignore keys changed in the last few minutes, otherwise live traffic reads as drift. [own: concurrent writes look like mismatches] [tools: db-postgres]
- Classify each difference as missing, extra or stale value, repair by replaying that key from the source, and count the repairs. [own: the class points to the pipeline stage at fault] [tools: broker-kafka]
- Alert on the repair rate; a nonzero steady rate means a bug, not noise. [own: a healthy pipeline repairs nothing]
- Sample rather than scan when the store is huge: a random 1 percent per night still finds a systematic fault within days. [own: assuming the fault touches more than a tiny share of keys]
## Avoid
- Treating a green consumer-lag dashboard as proof of correctness. [own: lag measures delay, not content]
- Comparing against the source live while it is being written. [own: the comparison races with writes]
- Fixing drift by hand in the derived store only. [own: the next rebuild overwrites it]
## Trade-offs
A full scan is complete and loads the source; sampling is cheap and probabilistic; digests need support on both sides. The check costs some read capacity every night.

Reversal trigger: Run the reconciliation audit daily while mismatches exceed 0.01% of rows; relax to weekly after 4 clean runs. [own: four clean daily runs show the cause is gone]

## Failure modes
- Drift unnoticed for weeks. Detect with the age of the last clean audit.
- Audit load hurting the source. Detect with source read latency during the audit window.
- False mismatches from time skew. Detect with the share of mismatches that vanish on re-read.
## Alternatives
- Source-side snapshot reads and digests, in db-postgres.
- Replay of corrected keys through the log, in broker-kafka; see derived-data-and-reprocessing.
- Application-level dual checks: none in tree as a module.
