---
id: multi-region-write-topology
cite: paper:spanner
evidence: moderate
thresholds: derived
decision: how writes are accepted across regions: one home region per record, multi-leader with merge, or a globally consensus-replicated store
tools: db-postgres, db-mongo
related: conflict-resolution-multi-writer, consistency-model-choice, partitioning-and-rebalancing, consensus-when-you-need-it
---
## When
Preconditions: Users or data are in at least two regions, you know the inter-region round trip (for example 70 to 150 ms across continents) and which records can tolerate conflicts. [own: planning figures, a judgement call of this card]
Scale: Needed when cross-region latency for writes exceeds 150 ms to the home region for more than 20% of users, or a regional outage must not stop writes. [own: planning thresholds, a judgement call of this card]
## Choose
- Prefer a home region per record or tenant: writes go to the home, other regions read replicas; conflict free by construction. [own: single writer per key, a judgement call of this card] [tools: db-postgres]
- Use globally consensus-replicated writes only when invariants span regions, and accept a commit latency of at least one cross-region round trip. [cite: paper:spanner]
- Use multi-leader (each region writes locally, async merge) only for data with a merge rule, such as counters, sets, last-writer with a per-field clock. [own: merge-rule precondition, a judgement call of this card] [tools: db-mongo]
- Pin a user to the home region of their data; route by tenant key. [own: routing rule, a judgement call of this card]
- Plan the region failover: promote a replica region with a drill every quarter. [own: cadence, a judgement call of this card] [tools: db-postgres]
- Keep reference data replicated everywhere, read locally. [own: read locality, a judgement call of this card]
## Avoid
- Multi-leader on data with uniqueness or balance constraints. [own: invariants break, a judgement call of this card]
- Wall-clock last-writer-wins without a bound on skew. [own: lost updates, a judgement call of this card]
- Assuming cross-region links never partition. [own: fault model, a judgement call of this card]
## Trade-offs
Home-region is simplest and cheapest, with remote write latency; consensus gives uniform semantics at constant latency cost; multi-leader gives local latency and merge complexity. Reverse from multi-leader when conflict rate exceeds 1% of writes.
## Failure modes
- Conflicts silently overwrite. Detect with conflict counter and a sample audit.
- Regional isolation causes divergence. Detect with replication lag per region pair, alert at 30 s.
- Failover with unreplicated tail. Detect with recorded last applied position per region.
## Alternatives
- Single region with replicas, built with db-postgres.
- Document store with multi-region replica sets, built with db-mongo.
- Distributed SQL: none in tree.
