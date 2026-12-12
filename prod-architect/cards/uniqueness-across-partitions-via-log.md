---
id: uniqueness-across-partitions-via-log
cite: paper:life-beyond-distributed-transactions
evidence: moderate
thresholds: derived
decision: how a uniqueness rule (one username, one seat, one coupon redemption) is enforced when data is spread over partitions or fed through a log
tools: broker-kafka, db-postgres
related: global-limits-and-aggregates-across-shards, idempotency-and-retries, application-validations-vs-database-constraints
---
## When
Preconditions: The value that must be unique can be named as a key, the claimant needs an answer (accepted or taken), and you know whether that answer must be synchronous or may arrive later. [own: the answer timing picks the pattern]
Scale: Needed when the data no longer fits one database node, or when claims arrive through a log with more than 1 partition, since a single node's unique index no longer sees all claims. [own: a unique index only sees rows on its own node]
## Choose
- While one database holds the data, use its unique constraint and treat the violation as the answer; nothing cheaper is correct. [own: the index sees every claim in one place] [tools: db-postgres]
- When sharded, make the unique value the shard key (or the first part of it); every claim for one value lands on one shard with one unique index. [cite: paper:life-beyond-distributed-transactions]
- Freeze the partition count or re-home the claim keyspace deliberately when it changes. [own: the key-to-partition mapping depends on the count, so raising it can split one value's claims across two partitions]
- When claims flow through a log, partition the log by the unique value; one consumer per partition applies claims in log order, the first wins, and later ones emit a rejection event. [own: a single ordered applier per value removes the race] [tools: broker-kafka]
- Where the answer can be asynchronous, accept the request, return a pending state, and notify the outcome; where it must be synchronous, take the claim against the owning shard directly. [own: the log path adds consumer latency to the answer]
- Several unique values in one request (name and email): reserve each as its own claim, then create the record, and release reservations if a later one fails; this is a small saga. [own: no single shard owns both values] [tools: db-postgres]
- Do not accept a claim by comparing logical timestamps at request time: the winner is known only after every competing claim is seen, and asking all nodes halts on one failure; decide where the log order is final. Only a hard uniqueness rule needs this, other constraints can be kept without it. [cite: ddia1:ch09 §Timestamp ordering is not sufficient]
## Avoid
- Check-then-insert in application code across shards or replicas. [own: two claimants both see the value free]
- Unique indexes on a replica or per shard when the value is not the shard key. [own: each shard accepts its own copy of the same value]
- Reservations with no expiry; a crashed claimant holds the value forever. [own: nobody is left to release it]
## Trade-offs
Routing by the unique value couples the partitioning to that rule; a second unique attribute needs its own reservation step. The log path is simple and scales but turns a yes or no into an eventual answer.

Reversal trigger: Use a single-partition lookup when the uniqueness rule's keys fit under 10 GB; use the log when claims arrive over 1000 per second across partitions. [own: 1000 claims per second exceeds one partition's lookup]

## Failure modes
- Duplicate values found later. Detect with a periodic group-by on the unique value, count above 0.
- Reservations stuck. Detect with the age of the oldest reservation without a record.
- A hot value (a coupon during a launch) overloading one partition. Detect with per-partition message rate skew.
## Alternatives
- Database unique constraint, in db-postgres.
- Single-partition ordered log applier, in broker-kafka.
- Consensus-backed lock service, see consensus-timeouts-leases-and-coordination-service; none in tree as a module.
