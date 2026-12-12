---
id: replication-log-format-choice
cite: ddia1:ch05
edition: 1e
evidence: moderate
thresholds: derived
decision: what form the replication log takes between a leader and its followers (statements, storage-level log, row-level log, or application triggers)
tools: db-postgres
related: change-data-capture, leader-failover-and-sync-replication
---
## When
Preconditions: One leader feeds followers, you must upgrade the database engine without a write outage, and you can say whether any non-database consumer (search index, warehouse, cache) must read the same change stream.
Scale: Matters once an engine upgrade window above a few minutes of write downtime is unacceptable, or at least one outside consumer needs the changes. [own: below that, the default log of your engine is enough] Numeric bar: a write downtime window over 5 minutes, or 1 or more outside consumers. [own: five minutes of write downtime exceeds most upgrade windows]
## Choose
- Prefer a row-level (logical) log when followers may run a newer engine version than the leader: it is decoupled from the storage format, so you upgrade followers first, fail over, then upgrade the old leader. [cite: ddia1:ch05] [tools: db-postgres]
- Accept a storage-level (physical) log only when leader and followers always run the same version and layout: it is a byte-level description of disk changes, so a version mismatch usually forces a write outage to upgrade. [cite: ddia1:ch05]
- Reuse the row-level log as the feed for outside consumers rather than building a second capture path, since it is easier for other programs to parse; see change-data-capture for seeding and ordering. [cite: ddia1:ch05]
- Choose statement shipping only if every statement is deterministic and side-effect free, as in an engine that requires that of its procedures; otherwise time functions, random values, triggers and order-dependent updates give each replica different data. [cite: ddia1:ch05]
- Use trigger-based capture only when you must replicate a subset, cross engines or run custom conflict logic, and budget for its higher write overhead and bug surface. [cite: ddia1:ch05]
- Seed a new follower from a consistent snapshot taken together with an exact log position, then replay from that position until caught up, so no change is missed or applied twice. [cite: ddia1:ch05]
## Avoid
- Shipping raw statements that call the clock or a random function. [cite: ddia1:ch05]
- Planning a zero-downtime engine upgrade on a storage-level log without first confirming that the engine accepts mixed versions between leader and follower. [own: a mismatch is found during the upgrade, when the rollback cost is highest]
- Copying data files from a live leader to build a follower. [cite: ddia1:ch05]
## Trade-offs
A row-level log costs a little more volume per multi-row statement than shipping the statement; in return it buys upgrade freedom and a reusable change feed. Reverse to a storage-level log when the same-version rule holds, you never feed outside consumers and byte-exact replicas matter more than upgrade freedom.

Reversal trigger: Move to a row-level log when over 1 outside consumer needs changes or an upgrade window above 5 minutes is not acceptable; keep statements only for single-version pairs. [own: a 5 minute write downtime is the common upgrade window limit]

## Failure modes
- Followers diverge from the leader after a nondeterministic statement. Detect with a periodic row-count and checksum comparison on a sampled table between leader and follower.
- A follower seeded from a copy without a log position silently misses or repeats changes. Detect with the same checksum comparison right after catch-up, and alert on a follower whose replayed position never reaches the leader's.
## Alternatives
- Physical replication of the engine log, a PostgreSQL technique (the db-postgres module ships one server and no replication topology), accepting the same-version rule.
- Logical replication slots, a PostgreSQL technique (the db-postgres module ships one server and no replication topology), which are the row-level choice.
- An outbox table read by a relay, see change-data-capture; none in tree as a separate module.
