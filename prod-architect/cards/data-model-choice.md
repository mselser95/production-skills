---
id: data-model-choice
cite: ddia2:ch03
edition: 2e
evidence: moderate
thresholds: derived
decision: whether the primary data model is relational, document or key-value, and how to handle many-to-many relationships
tools: db-postgres, db-mongo, db-mysql, db-dynamodb
related: index-and-access-path-choice, online-schema-change, graph-and-relationship-queries, event-sourcing-and-cqrs, declarative-queries-and-optimizer-search, schema-on-read-vs-schema-on-write, interleaved-hierarchical-schema, key-value-table-key-design
---
## When
Preconditions: You can list the entities, which of them are read together as one unit, how many relationships are many-to-many, and which queries join across entities. [own: these four facts decide between embedding and referencing]
Scale: A document store's hard per-document cap (16 MiB in the named document store, check yours) bounds embedding: parent size plus children times average child size must stay far below it, and read cost grows with the whole document. [own: the cap is a vendor fact, the inequality follows from it]
## Choose
- Default to relational with declared constraints: foreign keys and uniqueness reject bad writes that application code would let through. [own: a constraint fails at write time, a code check fails only if every writer remembers it] [tools: db-postgres]
- Use documents when a record is created, read and replaced as one unit, its shape varies per record, and cross-record joins are rare. [own: the document model wins on locality exactly under these conditions] [tools: db-mongo]
- Embed children only if bounded: with c children of average size s, the document is parent + c x s bytes, so c is bounded by (cap budget - parent) / s; otherwise reference. [own: arithmetic on a size budget you choose] [tools: db-mongo]
- Choose a key-value table with a partition and sort key only when every access pattern is known up front: each pattern is one key condition on the table or on a declared index, and a pattern without one is a scan. [own: the key design fixes which reads are cheap, a new pattern means a new index or table] [tools: db-dynamodb]
- Store semi-structured attributes in a typed JSON column inside the relational store before adopting a second database. [own: a second store adds sync, backup and failure modes] [tools: db-postgres]
- Normalise the source of truth; denormalise into read models you can rebuild from it. [own: separates the copy you may lose from the copy you may not]
- Write the evolution path down: add the column nullable, backfill, then add the constraint. [cite: paper:online-asynchronous-schema-change-f1] [tools: db-postgres]
## Avoid
- A document store chosen for schema flexibility while the code still assumes one shape: the schema then lives in code, undeclared. [own: flexibility moves the schema, it does not remove it]
- Copying the same value into many documents without a rebuild path. [own: each copy is an update that can be missed]
- Many-to-many links held in arrays that grow without bound. [own: document size grows with the link count and nears the cap]
## Trade-offs
Relational pays join and migration cost and buys constraints and ad hoc queries; documents buy locality (one read per unit) and cost consistency of duplicated fields. Reverse to relational when duplication bugs recur; reverse to documents when most queries fetch one aggregate by its key and joins are rare. Settle it by counting queries per access path from your logs.

Reversal trigger: Move off the document model when over 30% of reads join across documents or many-to-many links appear in more than 3 entities; move to relational earlier if cross-entity integrity is required. [own: three entities with many-to-many links make document joins pervasive]

## Failure modes
- Update anomalies in duplicated fields. Detect with a scheduled reconciliation query comparing copies, alerting on any mismatch.
- Documents approaching the size cap. Detect with the p99 document size as a fraction of the cap.
- Join explosion in the relational model. Detect with query plans showing rows examined far above rows returned.
## Alternatives
- Relational with JSON column, built with db-postgres.
- Document store, built with db-mongo (module is a single-node replica set).
- Relational on MariaDB, built with db-mysql (one node; replication, Galera and failover not shipped).
- Dedicated graph store: none in tree.
- Single table with entity-overloaded keys, built with db-dynamodb: wins when the access patterns are a closed list, each one a key condition on the table or one declared index; loses when a new question arrives that no key answers, because the answer is then a scan or a new index, not a query.
