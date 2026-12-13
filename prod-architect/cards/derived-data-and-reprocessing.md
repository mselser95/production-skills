---
id: derived-data-and-reprocessing
cite: paper:large-scale-incremental-processing
evidence: moderate
thresholds: derived
decision: how derived copies (indexes, caches, search, warehouse tables) are kept in sync with the source of truth and rebuilt after a bug
tools: broker-kafka, db-postgres, cache-redis, db-opensearch
related: change-data-capture, event-sourcing-and-cqrs, batch-pipeline-design, stream-joins-and-state, audit-trail-privacy-and-erasure, change-stream-bootstrap-and-catch-up, essential-state-and-accidental-complexity, lineage-recompute-vs-replicate, read-your-writes-over-derived-views, materialised-view-refresh-strategy, derived-data-reconciliation-audit, incremental-processing-with-notifications, versioned-batch-merge-warehouse, lambda-vs-kappa-reprocessing, data-contract-ownership-and-quality
---
## When
Preconditions: Each derived store has a named source of truth, a freshness budget in seconds and a rebuild procedure that has been run at least once. [own: an unrun rebuild has unknown duration]
Scale: A full rebuild takes log size / replay rate and must be shorter than the log's retention and your recovery objective; sampling m records finds a mismatch rate p with probability 1 - (1-p)^m, so spotting p = 0.1% with 95% confidence needs about 3000 samples. [own: binomial arithmetic that assumes independent sampling]
## Choose
- One writer to the source of truth; everything else derives from its committed log through an outbox or change capture. [own: a single write path removes ordering races between copies] [tools: db-postgres, broker-kafka]
- Make consumers idempotent and keyed by source version so replay and duplicates do no harm. [own: rebuilds and retries both redeliver events]
- Choose incremental versus full recomputation by measured cost: let k be the cost of handling one changed record incrementally divided by its cost in a full pass (the incremental system in the cited paper used roughly twice the resources of a batch system at equal throughput, so expect k above 1); with fraction f of the data changing per cycle incremental wins while f < 1/k. Use incremental processing on change notifications and a full rebuild for correctness. [cite: paper:large-scale-incremental-processing] [tools: broker-kafka]
- Rebuild into a shadow copy and then switch, so readers never see a half-built state. [own: a switch is atomic where an in-place rebuild is not] [tools: db-postgres]
- Version the derivation code; a bug fix means rebuilding from the log with the new version, not patching rows by hand. [own: hand patches are lost at the next rebuild]
- Track lag per derived store as offset behind the log head, with a budget. [own: lag is the staleness users see] [tools: broker-kafka]
- Treat caches as derived data and set a time to live as a backstop to invalidation. [own: invalidation can be missed, expiry cannot] [tools: cache-redis]
- Keep the previous version of each rebuilt output beside the new one and run a comparison job (row counts, distribution of key fields) before the switch, so a bad derivation is undone by repointing to the old version, not by repairing rows. [cite: ddia1:ch10]
- Decide which intermediate datasets of a rebuild are materialised: write one only when several later steps reuse it or when it is a restart point for a long rebuild, and let fusion remove the rest, since each persisted intermediate costs a full write and read of the data set. [cite: paper:flumejava]
- When a derived view must be rebuilt after a logic change, prefer replaying one retained log through one job over keeping a second batch implementation, see lambda-vs-kappa-reprocessing for the retention and replay arithmetic. [cite: paper:questioning-the-lambda-architecture]
## Avoid
- Writing to the database and the index in one request without a log. [own: a crash between the two writes leaves them different]
- A derived store that accepts direct writes. [own: those writes vanish at the next rebuild]
- Rebuilds that overwrite the live copy in place. [own: readers see a half-built state]
## Trade-offs
Derived views buy query speed and decoupled workloads and cost lag and rebuild tooling. Merge a view back into the source when it is rarely read or its lag budget cannot be met.

Reversal trigger: Rebuild a derived copy from source when its drift exceeds 0.1% of rows or an incremental fix takes longer than a full rebuild would; in a seeded simulation of 1 M rows a 1000-row sample missed 1 in 1000 drift 37% of the time and 95% detection needed 2990 rows, so size the sample from the drift the business tolerates. [cite: bench:audit-sample-detection]

## Failure modes
- Silent drift. Detect with a periodic sampled comparison sized by the Scale-line formula, alerting on any mismatch rate above your tolerance.
- Consumer stuck on a poison message. Detect with an offset that stops advancing while the log head moves.
- Rebuild takes longer than log retention. Detect by comparing measured rebuild time with retention each quarter.
## Alternatives
- Change log feeding consumers, built with broker-kafka.
- Materialised views inside the database, built with db-postgres.
- Cache with invalidation, built with cache-redis.
- Search index as a derived copy, built with db-opensearch: the unit's rule is that every index must be rebuildable from the source of record, and its snapshots shorten recovery without making the index the owner of the data; wins for text and filter queries over data written elsewhere, never as the system of record (no multi-document transactions, no read-your-writes).
