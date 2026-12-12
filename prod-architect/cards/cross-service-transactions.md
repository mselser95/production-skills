---
id: cross-service-transactions
cite: paper:sagas
evidence: moderate
thresholds: derived
decision: how a business operation that spans several services or databases stays consistent
tools: db-postgres, broker-kafka
related: idempotency-and-retries, isolation-level-choice, deterministic-transaction-ordering, distributed-commit-protocols, durable-workflow-execution, modular-monolith-runtime-split, partitioning-and-rebalancing, serializable-implementation-choice, transaction-scope-and-entity-groups, transaction-unit-and-savepoints, global-limits-and-aggregates-across-shards, outbox-relay-delivery-contract
---
## When
Preconditions: One operation changes state owned by more than one service or database, and for each step you can state its undo (compensation) or that none exists. [own: the compensation inventory is our checklist]
Scale: Hard above 3 participants per operation, or when a hop costs more than 50 ms across regions. [own: planning figures, not from a source]
## Choose
- Split data into entities so each transaction touches one entity, and let messages carry the follow-up work between them; this is a design stance, not a consolidation. [own: our reading of the entity-per-transaction argument] [cite: paper:life-beyond-distributed-transactions]
- Where the data genuinely belongs together, keep it in one database and one transaction; the cheapest distributed transaction is none. [own: sequencing rule from our design practice] [tools: db-postgres]
- Write the state change and the outgoing message in one local transaction (transactional outbox) and relay it afterward. The dual write between database and broker is the main way sagas break. [cite: paper:queues-databases] [tools: db-postgres, broker-kafka]
- Run long flows as a saga: local transactions, each with a compensating step run in reverse on failure; steps must be idempotent. [cite: paper:sagas] [tools: broker-kafka]
- Choose atomic commit with a replicated coordinator only when all participants are yours and a stuck coordinator is unacceptable. Plain two-phase commit blocks participants that hold locks when the coordinator fails. [cite: paper:consensus-on-transaction-commit]
- Buy a distributed SQL database when you need serializable multi-row transactions across partitions and accept commit latency that includes cross-replica agreement. [cite: paper:spanner] [cite: paper:cockroachdb]
- Consider ordered deterministic execution only if read and write sets are known before execution starts. [cite: paper:calvin]
- Reverse a saga to a single database when compensations become more complex than the data move. [own: reversal rule from operating practice]
- Keep a flat atomic transaction inside one ownership and failure domain, and use savepoints inside it for partial rollback; once a unit of work spans domains or lasts long enough that holding its locks blocks others, replace it with separately committed steps plus compensation instead of stretching one transaction. [cite: paper:transaction-concept]
## Avoid
- Sagas over steps with no compensation unless the irreversible step is placed last behind a pending state. [own: ordering rule from operating practice]
- Publishing to a broker and writing the database as two independent calls. [cite: paper:queues-databases]
## Trade-offs
A saga is available and loosely coupled but exposes intermediate states. Two-phase commit hides them but holds locks across rounds. A distributed SQL database moves the cost into latency and operations. Client-driven snapshot transactions over a sorted store (the incremental-processing design) trade lock cleanup after client crashes for scale. [cite: paper:large-scale-incremental-processing]

Reversal trigger: Merge two services into one transaction boundary when more than 20% of their operations need a saga with compensation, or a compensation fails more than once per 1000 runs. [own: a fifth of operations needing compensation means 1 in 5 carries an undo path; saga runs with a compensation step over the last quarter give the real share]

## Failure modes
- Lost or duplicate message from a dual write. Detect it by reconciling committed outbox rows against delivered messages, alarming on any gap.
- A saga stalls half-done. Detect it with the count of non-terminal flows past deadline above 0 for 15 minutes. [own: threshold is our heuristic]
- A compensation fails. Detect it with the compensation error counter and dead-letter depth above 0.
## Alternatives
- One database with real transactions, in db-postgres.
- Log-based saga events, in broker-kafka.
- Queue-based steps with retries, in broker-sqs.
- Transactional outbox overlay of db-postgres: see outbox-relay-delivery-contract for when it wins and what it does not promise.
