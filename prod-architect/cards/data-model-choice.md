---
id: data-model-choice
cite: ddia2:ch03
edition: 2e
evidence: moderate
thresholds: derived
decision: whether the primary data model is relational, document or key-value, and how to handle many-to-many relationships
tools: db-postgres, db-mongo, db-mysql
related: index-and-access-path-choice, online-schema-change, graph-and-relationship-queries, event-sourcing-and-cqrs
---
## When
Preconditions: You can list the entities, which are read together as one unit, how many relationships are many-to-many, and which queries must join across entities. [own: intake checklist, a judgement call of this card]
Scale: Documents suit units read whole and under about 1 MB; once more than 3 query paths join across entities, the relational model is cheaper. [own: planning thresholds, a judgement call of this card]
## Choose
- Default to relational with declared constraints: foreign keys and uniqueness catch bugs that application code misses. [own: default rule, a judgement call of this card] [tools: db-postgres]
- Use documents when a record is created, read and replaced as one unit, its shape varies per record, and cross-record joins are rare. [own: fit conditions, a judgement call of this card] [tools: db-mongo]
- Embed child data only when it is bounded (under about 100 children) and always read with the parent; reference otherwise. [own: bound is a planning figure] [tools: db-mongo]
- Store semi-structured attributes in a typed JSON column inside the relational store before adopting a second database. [own: one store is cheaper than two] [tools: db-postgres]
- Normalise the source of truth; denormalise into derived read models you can rebuild. [own: separate truth from copies, a judgement call of this card]
- Write the schema evolution path down: add column nullable, backfill, then constrain. [cite: paper:online-asynchronous-schema-change-f1] [tools: db-postgres]
## Avoid
- A document store chosen for schema flexibility while the code still assumes a fixed shape: the schema lives in code, undeclared. [own: implicit schema, a judgement call of this card]
- Duplicating a value in 3 or more documents without a rebuild path. [own: update anomaly, a judgement call of this card]
- Modelling many-to-many links inside arrays that grow without bound. [own: unbounded growth, a judgement call of this card]
## Trade-offs
Relational pays join and migration cost and buys constraints and ad hoc queries. Documents buy locality (one read per unit) and cost consistency of duplicated fields. Reverse to relational when data duplication bugs appear twice in a quarter; reverse to documents when over 80% of queries fetch one aggregate by key.
## Failure modes
- Update anomalies in duplicated fields. Detect with a reconciliation query comparing copies, run daily, alert on any mismatch.
- Document growth beyond the size limit. Detect with the p99 document size against the limit, alert at 50%.
- Join explosion in the relational model. Detect with query plans showing rows examined above 100 times rows returned.
## Alternatives
- Relational with JSON column, built with db-postgres.
- Document store, built with db-mongo.
- Relational with a different replication story, built with db-mysql.
- Dedicated graph store: none in tree.
