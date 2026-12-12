---
id: schema-on-read-vs-schema-on-write
cite: ddia2:ch03
edition: 2e
evidence: moderate
thresholds: derived
decision: whether the store enforces record shape when data is written or leaves each reader to interpret shape when data is read
tools: db-postgres, db-mongo
related: data-model-choice, encoding-and-schema-evolution
---
## When
Preconditions: You know how many independent writers produce the records, whether you control all of them, and how often the shape changes in a quarter. [own: writer count and change rate decide where checks belong]
Scale: Reader-side interpretation gets costly when more than 3 readers each carry their own handling of old shapes. [own: assuming each reader's handling is maintained separately]
## Choose
- Enforce shape at write time in db-postgres when several writers share the data and an invariant (required field, type, key) must hold for every reader. [cite: ddia2:ch03] [tools: db-postgres]
- Accept shape-at-read when records come from systems you do not control or vary legitimately by type, and give every record a version field. [cite: ddia2:ch03] [tools: db-mongo]
- Migrate by writing the new shape and reading both until old records are rewritten, instead of one big migration. [own: reading both removes the window where readers fail]
- Keep one shared parsing function per record type so the dialect handling lives in one place. [own: duplicated handling drifts the first time a field changes]
## Avoid
- Calling a store schemaless: the code that reads it still assumes a shape. [cite: ddia2:ch03]
- Skipping validation at the edge because the database accepts anything. [own: bad records become a read-time failure far from their source]
## Trade-offs
Write-time checks reject bad data early but slow shape changes; read-time handling eases changes and moves failures to every consumer.

Reversal trigger: Move to enforced write schema when over 5% of reads fail from shape errors or over 3 readers each reinterpret the shape. [own: a twentieth of reads failing shape checks signals missing enforcement]

## Failure modes
- Readers crash on unseen shapes. Detect it with parse error counts per record version.
- Old versions never retired. Detect it with the share of records at versions older than current, reported weekly.
## Alternatives
- Relational constraints in db-postgres.
- Document store in db-mongo with optional validation.
- Typed encoding with a registry; none in tree.
