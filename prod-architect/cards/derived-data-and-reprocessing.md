---
id: derived-data-and-reprocessing
cite: paper:large-scale-incremental-processing
evidence: moderate
thresholds: derived
decision: how derived copies (indexes, caches, search, warehouse tables) are kept in sync with the source of truth and rebuilt after a bug
tools: broker-kafka, db-postgres, cache-redis
related: change-data-capture, event-sourcing-and-cqrs, batch-pipeline-design, stream-joins-and-state
---
## When
Preconditions: Each derived store has a named source of truth, a freshness budget in seconds and a rebuild procedure that has been run at least once. [own: three-artifact precondition, a judgement call of this card]
Scale: With more than 2 derived copies of the same data, ad hoc dual writes become the top source of drift; budget a full rebuild under 24 hours. [own: planning thresholds, a judgement call of this card]
## Choose
- One writer to the source of truth; everything else derives from its committed log via an outbox or change capture. [own: single write path, a judgement call of this card] [tools: db-postgres, broker-kafka]
- Make consumers idempotent and keyed by source version so replay or duplicates do no harm. [own: replay safety, a judgement call of this card]
- Incremental updates for freshness, full rebuild for correctness; schedule a rebuild into a shadow copy then switch. [cite: paper:large-scale-incremental-processing] [tools: broker-kafka]
- Version the derivation code; a bug fix means rebuilding from the log with the new version, not patching rows. [own: rebuild rule, a judgement call of this card]
- Track lag per derived store as offset behind head, with a budget. [own: lag metric, a judgement call of this card] [tools: broker-kafka]
- Caches are derived data too: set a time to live as a backstop to invalidation. [own: backstop rule, a judgement call of this card] [tools: cache-redis]
## Avoid
- Writing to the database and the index in the same request without a log. [own: dual write, a judgement call of this card]
- A derived store that accepts direct writes. [own: lost on rebuild, a judgement call of this card]
- Rebuilds that overwrite the live copy in place. [own: availability, a judgement call of this card]
## Trade-offs
Derived views buy query speed and decoupled workloads; cost lag and rebuild tooling. Reverse (merge back into the source) when a view is read less than once a day, or lag budget cannot be met.
## Failure modes
- Silent drift. Detect with a periodic sampled comparison, alert on mismatch rate above 0.1%.
- Consumer stuck on a poison message. Detect with offset not advancing for 5 minutes.
- Rebuild takes longer than the log retention. Detect by comparing rebuild time with retention each quarter.
## Alternatives
- Change log feeding consumers, built with broker-kafka.
- Materialised views inside the database, built with db-postgres.
- Cache with invalidation, built with cache-redis.
