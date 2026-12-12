---
id: schema-change-snapshot-versions
cite: paper:online-schema-evolution-almost-free
evidence: moderate
thresholds: derived
decision: how a schema change on a multi-version (snapshot) database stays non-blocking, and what the application must still do
tools: db-postgres
related: online-schema-change, encoding-and-schema-evolution, api-versioning-and-compatibility
---
## When
Preconditions: The database keeps several row versions for snapshot reads, the change is an add or alter of a column or index on a table with live traffic, and you know the table's size and its write rate. [own: row count and write rate bound the time of a rewrite]
Scale: Tables above a few million rows, or any change that holds a lock for more than a second on a busy table. [own: threshold chosen here, assuming rewrites take minutes above it] Numeric bar: 1 million rows or more, or locks over 1 s. [own: a million rows makes a table rewrite last minutes]
## Choose
- Prefer changes that touch only the catalogue (an added nullable column, a column with a constant default on a recent engine) over a full table rewrite. [own: metadata-only changes take a short lock whatever the table size] [tools: db-postgres]
- On a snapshot database, let in-flight transactions keep reading under the schema they began with while new ones see the new schema; the research shows this versioning can come with little blocking. [cite: paper:online-schema-evolution-almost-free]
- Treat the schema version as part of the snapshot: a long-running transaction can hold an old shape for the whole of its life, so keep old versions until the oldest transaction using them ends. [cite: paper:online-schema-evolution-almost-free]
- Run the change in expand, migrate, contract steps, so old and new application versions both work against every intermediate schema. [own: rolling deploys run both versions at once]
- Set a lock timeout of a few seconds on the migration session and retry, so a queued schema lock does not block all traffic behind it. [own: a waiting exclusive lock blocks later readers] [tools: db-postgres]
## Avoid
- Assuming the paper's result describes your engine: the near-free behaviour is a research design, and engines differ in locks they take for the same statement. [own: check the lock mode in the docs and in a staging run]
- Dropping or renaming a column in the same release that stops using it. [own: the previous app version still runs for a rollout window]
## Trade-offs
Versioned schemas give non-blocking changes and cost engine complexity and storage for older shapes until old transactions end; rewriting a table gives a clean layout and costs lock time and IO. Reverse to a copy-and-swap rewrite when the new layout changes row format and the table is write-light.

Reversal trigger: Break a change into steps when a table exceeds 1 million rows or any lock lasts over 1 s; retry statements rather than lengthen lock timeouts. [own: one second of lock stalls a busy table's queue]

## Failure modes
- Migration waits behind a long transaction and then blocks traffic. Detect with lock wait time and the age of the oldest open transaction.
- Backfill saturates IO. Detect with replication lag and disk utilisation during the migration.
## Alternatives
- Expand-migrate-contract with application dual writes, described in online-schema-change; built with db-postgres.
- Online schema tool for MySQL: none in tree.
