---
id: key-value-table-key-design
cite: paper:dynamodb-predictable-performance
evidence: moderate
thresholds: derived
decision: how a managed key-value table gets its partition key, sort key and indexes so every access pattern is one key condition, and when the table is the wrong store
tools: db-dynamodb
related: data-model-choice, shard-key-choice-by-access-pattern, hot-key-and-skew-mitigation, lost-update-prevention-choice, idempotency-and-retries
---
## When
Preconditions: You can write down every access pattern before the table exists, each with its operation, key condition, expected result count and consistency need, and an item stays well under the 400 KB item limit, attribute names included. [own: the key design is the query plan, so a pattern missing from the list is a scan later]
Scale: One partition serves about 3000 read and 1000 write capacity units per second, a Query page stops at 1 MB, and a transaction holds up to 100 actions and 4 MB at twice the write cost. [own: figures quoted from the module README, which takes them from vendor documentation and does not re-verify them]
## Choose
- Start from the pattern table: one row per pattern with operation, key condition, index and count, and make each a GetItem or a Query that binds the partition key by equality; the module's gate fails when a test does not send its pattern's declared operation and key expression. [own: a pattern that is not tested drifts silently when someone edits a key]
- Pick a partition key of high cardinality, an entity id rather than a date, a status or a counter, because throughput is divided among partitions and capacity cannot be bought for one hot key. [cite: paper:dynamodb-predictable-performance]
- Overload the keys with an entity prefix (`CUSTOMER#id`, a sort key that begins with the entity kind) so a list is one Query with `begins_with`, and add a secondary index only for a pattern the table's keys cannot answer, projecting only what that pattern reads. [own: every index taxes every write, so an index no pattern reads is pure cost]
- Guard each update with a version condition and treat a failed condition as a business outcome that is never retried; claim an idempotency token inside the same transaction as the write, and let its expiry be checked by the claim condition because TTL deletion lags by days. [own: a standalone token write can survive a crash between two requests and point at nothing]
- Choose on-demand billing until traffic is known; move to provisioned only when the steady rate has been predictable for 4 weeks or more and sustained use would stay above about 30 percent of what you provision. [own: the module's stated rule, planning figures to replace with your own measurement]
## Avoid
- A Scan on a request path; allow one only as a marked offline job under its own narrow role. [own: a scan cost grows with the table, not with the answer]
- Reading your own write from a global secondary index; those reads are eventually consistent only (a local index allows consistent reads, a vendor rule the module does not exercise), so poll to convergence or read the table. [own: the index lags the table by an unbounded interval]
- Storing blobs in items; keep the bytes in an object store and a pointer here. [own: an item over 400 KB is refused outright]
## Trade-offs
One table with overloaded keys answers the listed patterns at predictable cost and refuses everything else: a new question needs a new index or a backfill, not a new query. Table keys and local indexes cannot be changed after creation (the unit refuses a changed key schema; the local-index rule is vendor documentation), so the pattern table must be right before the first deploy. A relational store answers questions nobody listed at the price of a planner, a primary to size and vacuum work. Move back to a relational store the first time two new access patterns arrive in one quarter that no key can answer.

Reversal trigger: Move to a relational store when over 20% of access patterns need ad hoc filters or joins, or index count passes 5. [own: five indexes is the usual cap before write cost dominates]

## Failure modes
- Throttling on a hot partition: detect with the throttled-request metric per table and index, and alarm on any sustained rate.
- A global secondary index that lags its table: detect with the index replication delay metric and alarm above the freshness promise.
- Expired idempotency items still readable after their time: detect by a read that returns an item with a past expiry, and make every read filter it.
- Not proven by the module: it tests on an emulator that ignores capacity, signatures, throttling and real concurrency, so ceilings, retries under contention and cost at volume are measurements to take in the service.
## Alternatives
- Relational store, built with db-postgres: wins when questions are not known in advance or constraints span rows.
- Document store, built with db-mongo: wins when documents are queried by several fields and the shape varies.
- Wide-column store with tunable quorums, built with db-cassandra: wins when you run the cluster and need control of replication; the module ships a single node.
- Managed key-value table, built with db-dynamodb: wins for a closed list of key-based patterns with idempotent conditional writes; the unit is a design-and-contract template, not a deployment, and the service-side infrastructure code must set point-in-time recovery, deletion protection and alarms.
