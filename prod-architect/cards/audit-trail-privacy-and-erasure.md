---
id: audit-trail-privacy-and-erasure
cite: ddia2:ch14
edition: 2e
evidence: moderate
thresholds: derived
decision: how personal data is minimised, audited and erased across the source store and every derived copy
tools: db-postgres, broker-kafka
related: derived-data-and-reprocessing, multi-tenancy-data-isolation, blob-and-object-storage, event-sourcing-and-cqrs, personal-data-collection-and-retention-limits, disaster-recovery-and-backup-policy
---
## When
Preconditions: You have an inventory of personal data fields, where each lives (source, derived stores, logs, backups) and a legal retention period for each. [own: erasure can only reach copies you know exist]
Scale: Erasure must finish within the legal deadline (often about one month; confirm with counsel), so the longest copy lifetime, such as a backup rotation, must be under that deadline or the copy must be unreadable by key destruction. [own: deadline comparison, the legal figure comes from counsel] Numeric bar: copy lifetime of 30 days or less, minus the erasure job's run time. [own: a month is the usual statutory erasure window, so confirm with counsel]
## Choose
- Collect the minimum: drop fields nobody queries and set a retention period per field at design time. [own: data never collected cannot leak or need erasing]
- Keep personal data in few tables keyed by a subject id, and let other tables hold only that id. [own: erasure then touches one place] [tools: db-postgres]
- Key streams and events by a random pseudonymous token that maps to the subject in one table, never by the personal value itself; erasure deletes the mapping row and, for compacted topics, writes a tombstone for the token. [own: resolves the conflict between compaction keys and the ban on personal data in keys] [tools: broker-kafka]
- Bound erasure time through compaction, and only while the partition keeps receiving records: a record is cleaned only after its segment closes, the active segment is never compacted, and the erasure tombstone itself lands in the active segment. The segment closes at the segment time limit (7 days by default) or size limit, or sooner at the maximum compaction lag L (default unlimited, so no bound); the broker evaluates a roll when a record is appended, so do not rely on a roll without traffic. Write a heartbeat record to every compacted partition every h; then erasure takes at most about L + h + cleaner run time, and the tombstone stays for the delete-retention period (24 hours by default) so late readers see it. [own: a roll is triggered by appends, so an idle partition needs a periodic record to move the tombstone out of the active segment] [tools: broker-kafka]
- Encrypt personal fields per subject with a key you can destroy: this makes copies unreadable only if no key copy survives in any backup, replica or key-service history, and whether unreadable counts as erased is a legal question some regulators treat differently, so decide it with counsel. [own: a surviving key copy keeps every ciphertext readable, so the guarantee holds only if all copies are destroyed]
- Run erasure as a workflow that fans out to every derived store with a recorded completion per store (a workflow engine or a job table, not a cache). [own: a missed store is detectable only if each reports]
- Keep an audit log that is append-only, with separate permissions, recording who read which subject and why; chain entry hashes and publish the head to a system outside the log's own administrators, since a chain proves tampering only against an anchored head. [own: a rewritten chain is self-consistent without an external anchor] [tools: db-postgres]
- Keep personal data out of metric labels and logs. [own: these are copied widely and rarely erasable]
## Avoid
- Treating a soft-delete flag as erasure. [own: the data remains and is still recoverable]
- Immutable logs that embed personal data in plain text. [own: they cannot be edited, so erasure is impossible]
- Copying raw production data into non-production environments. [own: those copies sit outside every erasure workflow]
- Erasure from an append-only log by appending a deletion event: the data stays readable, so plan a rewrite of the affected log segments, and list each backup and storage-layer copy with its own purge path, since the rewrite does not reach them. [cite: ddia1:ch11]
## Trade-offs
Key destruction buys fast removal across all copies and costs key management and a lookup per read; physical deletion needs no key service but cannot reach immutable copies. Choose per copy type, not once.

Reversal trigger: Switch a copy from key destruction to physical deletion when its key lookups add more than 5 ms to p99 reads or the key service availability falls below that of the data store. [own: 5 ms is one tenth of a typical 50 ms read budget]

## Failure modes
- An erased subject reappears from a replay or restore. Detect by running a tombstone check after every restore.
- A derived store missed by erasure. Detect with a periodic scan for ids on the erased list.
- Erasure pending on an idle partition: the old value stays because no roll happened. Detect with the age of the oldest uncompacted erased key and the partition's dirty ratio, and with an audit job that reads back erased keys after L + h and alerts on any value found.
- Audit log gaps. Detect with sequence-gap checks and chain verification against the anchored head.
## Alternatives
- Row deletion with retention jobs, built with db-postgres.
- Log compaction with tombstones, built with broker-kafka.
- Short time-to-live caches, built with cache-redis (the module's cache keeps nothing across a restart by default).
