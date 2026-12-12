---
id: fencing-tokens-and-exclusive-ownership
cite: paper:leases
evidence: strong
thresholds: derived
decision: how each kind of guarded resource enforces a fencing token, so a paused or partitioned former holder cannot corrupt it
tools: db-postgres
related: consensus-when-you-need-it, failure-detection-and-timeouts, leader-failover-and-sync-replication, idempotency-and-retries, consensus-engineering-gap, consensus-timeouts-leases-and-coordination-service, auto-sharding-service, clock-source-by-use
---
## When
Preconditions: consensus-when-you-need-it has already decided you need a lease and a fencing token; this card decides how the resource checks it, and you can list each resource a holder writes to. [own: the card starts at enforcement, which the neighbouring card leaves open]
Scale: A pause after the holder last checked its lease and before its write opens the window, whatever the term; a shorter term only lowers the chance, so the token is needed at every term above zero. [own: argument from the order of check and write] Numeric bar: a holder pause over 1 s. [own: one second covers typical stop-the-world and host stalls]
## Choose
- Enforce at the resource, not in the holder: the resource keeps the highest token seen and rejects lower ones. [own: the holder is the party that cannot be trusted after a pause]
- Relational row: store the token (an epoch or version) in the row or a guard row and make the write conditional on it in the same statement. [own: a conditional statement is atomic with the check] [tools: db-postgres]
- Object or key-value store: use the store's conditional write on a version or entity tag, with the token inside the guarded record. [own: conditional writes are the store's compare-and-set]
- Message consumers: stamp each produced message with the token and let the downstream consumer drop stale-token messages. [own: the consumer is the guarded resource]
- Resources with no conditional write: make the operation idempotent, or route writes through one gatekeeper that checks tokens. [own: fallback when the resource cannot compare]
- Renew the lease at one third of its term so two renewals can fail before expiry, and have the holder treat it as expired early by a margin for clock-rate drift: the holder's monotonic clock and the grantor's can run at rates differing by a small fraction e, so margin = e x term. [own: a rate difference accumulates over the term, so the margin scales with the term]
- For efficiency-only locks that avoid duplicate work, an expiring key suffices if a double run is cheap and harmless. [own: classification by cost of failure]
- Know the limit of a token: it stops an honest holder that wakes from a pause, not one that forges a token, so keep the check at the resource even for your own clients and do not read it as protection against a hostile node. [cite: ddia1:ch08 §Fencing tokens]
## Avoid
- Assuming a lock is still held after any pause without re-checking at the resource. [own: the lease may have expired during the pause]
- Counters that restart from zero after failover. [own: a lower token would then look newer]
## Trade-offs
Enforcement adds a field on every guarded write and a check at the resource, and buys safety under pauses and partitions. Use a plain lease only when double execution is harmless.

Reversal trigger: Add storage-side token checks when a holder pause longer than 1 s is possible, such as garbage collection or a stalled host; tokens are not needed when the resource itself serializes writers. [own: a one second pause is within common collector or host stall tails]

## Failure modes
- Two actors write at once. Detect with the rejected-token counter (the guard working) and with double side effects found in audits.
- Token counter resets after failover. Detect with a token going backwards in logs.
- Lease expires mid-task. Detect with task duration p99 against the term.
## Alternatives
- Row version or epoch column in the database, built with db-postgres.
- Expiring key for soft locks, built with cache-redis.
- Coordination service: none in tree.
