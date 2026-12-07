---
id: personal-data-collection-and-retention-limits
cite: ddia2:ch14
edition: 2e
evidence: contested
thresholds: derived
decision: which personal data a system collects, for what stated purpose, and how long it keeps it
tools:
related: audit-trail-privacy-and-erasure, multi-tenancy-data-isolation
---
## When
Preconditions: The system stores data about identifiable people, and you can list each field, the purpose that justified it and who can read it. [own: a field without a listed purpose has no case for staying]
Scale: Review each store once it holds data on more than 10000 people or any category of sensitive data, since a breach then affects many at once. [own: planning figure; a review costs hours against an incident costing weeks]
## Choose
- Collect only the fields a named feature uses, and drop the rest at the edge, because data held is a liability as much as an asset. [cite: ddia2:ch14]
- Attach a purpose and a retention period to each field, and delete or aggregate when it lapses. [cite: ddia2:ch14]
- Keep derived data (features, analytics) traceable to its source records so a deletion request reaches every copy. [own: an untracked copy outlives the erasure of its source]
- Where a model decides about people (credit, hiring, moderation), keep a human review path and log the inputs of each decision. [cite: ddia2:ch14]
- Separate identifiers from behavioral data with a key held elsewhere, so analysts work without names. [own: separating the key limits what a leaked table reveals]
## Avoid
- Keeping data just in case it is useful later. [cite: ddia2:ch14]
- Treating consent as a click-through that users cannot refuse without losing the service. [cite: ddia2:ch14]
- Assuming that dropping a protected attribute removes its effect: location, network address or similar fields can stand in for it, so before a model or rule uses them compare outcome rates between groups and keep a route for the affected person to contest an individual decision. [cite: ddia1:ch12]
## Trade-offs
Less retention lowers breach impact and legal exposure and removes history that analysis or debugging could have used; it needs a deletion pipeline that works.
## Failure modes
- Data surviving past its retention period. Detect it with a scan counting rows older than the period per store.
- Erasure missing a copy. Detect it with a periodic test deleting a seeded record and searching all stores.
## Alternatives
- Deletion and masking in db-postgres with scheduled jobs.
- Event store erasure by crypto-shredding in audit-trail-privacy-and-erasure; none in tree.
- Contractual controls only; none in tree.
