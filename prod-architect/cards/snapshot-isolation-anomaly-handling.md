---
id: snapshot-isolation-anomaly-handling
cite: paper:making-snapshot-isolation-serializable
evidence: strong
thresholds: derived
decision: when an application running at snapshot isolation needs a code change, a stronger level, or neither, to avoid write skew
tools: db-postgres, db-sqlserver
related: isolation-level-choice, serializable-implementation-choice, application-validations-vs-database-constraints, isolation-verification-by-history-checking, lost-update-prevention-choice, phantom-and-overlap-constraint-choice, long-read-snapshot-and-vacuum-horizon
---
## When
Preconditions: You can enumerate the application's transaction programs, which rows each reads and writes, and whether any invariant spans two rows written by different programs. [own: the check is a graph over programs]
Scale: Worth the analysis when more than a handful of transaction types touch shared invariants. [own: with a few types the pairwise check is small enough to do by hand] Numeric bar: 3 or more transaction types sharing an invariant. [own: three transaction types sharing a rule is more than a handful]
## Choose
- Declare uniqueness and references as database constraints; framework validations that read and then write let two concurrent requests both pass. [cite: paper:feral-concurrency-control]
- Analyse the programs statically: build the graph of read-write conflicts between them and look for a cycle with two consecutive read-write edges, the shape the analysis shows is needed for a snapshot-isolation anomaly. [cite: paper:making-snapshot-isolation-serializable]
- Remove a flagged pair by promotion, making the reading transaction lock or write the row it read, or by materializing the conflict in a row both write. [cite: paper:making-snapshot-isolation-serializable] [tools: db-postgres]
- Use the database's serializable level when the transaction mix is not enumerable or changes often, and budget retries for its aborts. [own: static analysis goes stale with every new program]
- When availability under partition outweighs the invariant, design for what coordination-free transactions can give: read committed style guarantees and atomic visibility are achievable, while snapshot isolation and serializability are not. [cite: paper:highly-available-transactions]
- Keep the analysis result in a table beside the schema, one row per transaction pair. [own: the next change needs the previous verdicts]
- Do not trust a level's name across engines: the ANSI phenomena definitions are ambiguous and omit anomalies such as lost update and write skew, and snapshot isolation sits outside that ladder, so read what the engine documents for the level. [cite: paper:ansi-sql-isolation-critique]
## Avoid
- Believing repeatable read in the database rules out write skew. [cite: paper:making-snapshot-isolation-serializable]
- Expecting a highly available multi-region store to prevent lost updates without coordination. [cite: paper:highly-available-transactions]
## Trade-offs
Promotion adds lock waits and false conflicts. Serializable mode adds aborts and tracking memory in exchange for no analysis.

Reversal trigger: Move a transaction to serializable when write skew is demonstrated on at least 1 invariant; otherwise keep snapshot isolation. [own: one reproduced anomaly is proof enough for action]

## Failure modes
- New transaction type reintroduces skew. Detect with an invariant checker query run on a schedule.
- Retry storms under serializable mode. Detect with serialization-failure rate per endpoint.
- Promoted row becomes hot. Detect with lock wait time on that row.
## Alternatives
- Serializable level in db-postgres: wins when the mix is large or fluid.
- Per-row optimistic version column, handled in the application on db-postgres.
- Row-versioned reads on SQL Server, built with db-sqlserver (a development and CI topology on the Developer edition, not licensed for production): the database runs with read-committed snapshot and snapshot isolation on, so readers read the last committed version and never block writers, at the cost of version-store space in tempdb; the unit's live lane has never been executed, so treat the settings as hermetically checked, not measured.
