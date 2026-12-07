---
id: fencing-tokens-and-exclusive-ownership
cite: paper:leases
evidence: strong
thresholds: derived
decision: how a lock or leader role is held so a paused or partitioned former holder cannot corrupt shared state
tools: db-postgres, cache-redis
related: consensus-when-you-need-it, failure-detection-and-timeouts, leader-failover-and-sync-replication, idempotency-and-retries
---
## When
Preconditions: A resource must be touched by one actor at a time (a job, a partition, a file), and the resource can check a number you send with each write. [own: checkable-resource precondition, a judgement call of this card]
Scale: Needed whenever the lease term is shorter than the longest pause a holder can suffer, which is common at a term under 30 seconds. [own: planning threshold, a judgement call of this card]
## Choose
- Use a lease with a term (time-bound), renewed at one third of the term. [cite: paper:leases] [tools: db-postgres]
- Issue a monotonically increasing fencing token with every grant; the resource rejects any write carrying a lower token than one already seen. [own: token design, a judgement call of this card] [tools: db-postgres]
- Keep the counter in a store with linearizable increments (a consensus-backed store or a single database row). [own: counter requirement, a judgement call of this card] [tools: db-postgres]
- When the resource cannot check tokens, make the writes idempotent or conditional on a version column. [own: fallback rule, a judgement call of this card] [tools: db-postgres]
- For efficiency-only locks (avoiding duplicate work), a simple expiring key is enough; the harm of a double run must be small. [own: cost classification, a judgement call of this card] [tools: cache-redis]
- Never use wall clocks across hosts to decide that a lease is still valid; account for skew in the term. [own: clock rule, a judgement call of this card]
## Avoid
- Believing a lock is held after a pause without re-checking. [own: stale holder, a judgement call of this card]
- A single-node key store lock for correctness-critical work. [own: failover loses lock, a judgement call of this card]
## Trade-offs
Fencing adds a field on every write and a check at the resource; it buys safety under pauses and partitions. Reverse to a plain lease only when double execution is harmless and idempotent.
## Failure modes
- Two actors write at once. Detect with rejected-token counter above zero (the guard working) and double side effects in audits.
- Token counter resets after failover. Detect with a token going backwards in logs.
- Lease expires mid-task. Detect with task duration p99 against the term.
## Alternatives
- Row version or advisory lock in the database, built with db-postgres.
- Expiring key for soft locks, built with cache-redis.
- Coordination service: none in tree.
