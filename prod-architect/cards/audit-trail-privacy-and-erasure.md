---
id: audit-trail-privacy-and-erasure
cite: ddia2:ch14
edition: 2e
evidence: moderate
thresholds: derived
decision: how personal data is minimised, audited and erased across the source store and every derived copy
tools: db-postgres, broker-kafka, cache-redis
related: derived-data-and-reprocessing, multi-tenancy-data-isolation, blob-and-object-storage, event-sourcing-and-cqrs
---
## When
Preconditions: You have an inventory of personal data fields, where each is stored (source, derived, logs, backups) and a legal retention period for each. [own: inventory precondition, a judgement call of this card]
Scale: Needed from the first personal record; deletion must complete within the legal window, commonly 30 days, across all copies including backups on their rotation. [own: planning figure, confirm with counsel]
## Choose
- Collect the minimum: drop fields nobody queries and set retention per field at design time. [own: minimisation rule, a judgement call of this card]
- Keep personal data in few tables keyed by a subject id; other tables hold only that id. [own: single place to erase, a judgement call of this card] [tools: db-postgres]
- Encrypt personal fields per subject with a key you can destroy; destroying the key erases every copy, including backups and log segments. [own: crypto-erasure, a judgement call of this card] [tools: db-postgres, broker-kafka]
- Erasure runs as a workflow fanned out to every derived store, with a recorded completion per store. [own: erasure as a process, a judgement call of this card] [tools: cache-redis]
- Audit log: append-only, separate permissions, records who accessed which subject and why; hash-chain entries to expose tampering. [own: audit design, a judgement call of this card] [tools: db-postgres]
- Do not put personal data in event keys, topic names, metrics labels or logs. [own: leakage paths, a judgement call of this card] [tools: broker-kafka]
## Avoid
- Treating a soft delete flag as erasure. [own: data remains, a judgement call of this card]
- Immutable logs that embed personal data in plain text. [own: cannot erase, a judgement call of this card]
- Sharing raw production data with non-production. [own: exposure, a judgement call of this card]
## Trade-offs
Crypto-erasure buys fast removal across copies and costs key management and read overhead. Reverse to physical deletion only where no append-only copies exist.
## Failure modes
- Erased subject reappears from a replay or restore. Detect by running a tombstone check after every restore.
- A derived store missed by erasure. Detect with a periodic scan for subject ids from the erased list.
- Audit log gaps. Detect with sequence gap check and chain verification.
## Alternatives
- Row deletion with retention jobs, built with db-postgres.
- Log compaction with tombstones, built with broker-kafka.
- Short time to live caches, built with cache-redis.
