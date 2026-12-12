---
id: deterministic-transaction-ordering
cite: paper:calvin
evidence: moderate
thresholds: derived
decision: whether cross-partition transactions commit through two-phase commit or run in a pre-agreed global order that every replica executes the same way
tools: db-postgres
related: distributed-commit-protocols, cross-service-transactions, replicated-state-machine-scope
---
## When
Preconditions: Transactions are short stored procedures whose read and write keys you can list before running them, partitions are many, and contention on hot keys is high. [own: key sets known upfront are the entry condition]
Scale: Consider it when more than 10 percent of transactions span partitions, since each of those pays a commit round trip otherwise. [own: planning figure assuming one extra round trip per distributed commit]
## Choose
- Agree on the order before execution: a sequencing layer batches incoming transactions per short epoch (10 ms in the paper) and replicates the batch order. [cite: paper:calvin]
- Run each batch deterministically on every replica from the same order, using locks taken in that order, so replicas converge without a commit vote. [cite: paper:calvin]
- Replicate the input log instead of the effects, so a failed replica is rebuilt by replaying the log. [cite: paper:calvin]
- For transactions whose keys depend on data they read, run a cheap reconnaissance read first and abort and retry if the keys moved. [cite: paper:calvin]
- Stay on single-node transactions in db-postgres if almost all work touches one partition. [own: the sequencing layer adds the epoch delay to every transaction] [tools: db-postgres]
- If transactions are short stored procedures over data that fits in memory, run each partition on one thread with no locks or latches and make replicas, not a redo log, carry durability. [cite: paper:end-of-an-architectural-era]
- Choose a single-threaded, lock-free partition engine only if you can drop buffer management, locking, latching and logging together; removing one alone barely helps. [cite: paper:oltp-through-looking-glass]
## Avoid
- Interactive transactions where a client holds locks across user think time. [own: a deterministic order has no place for open-ended waits]
- Nondeterministic calls (clock reads, random numbers) inside the transaction body. [cite: paper:calvin]
## Trade-offs
Latency rises by the batch interval and coordination work moves to the sequencer; throughput under contention improves because no locks are held across commit rounds.

Reversal trigger: Revert to two-phase commit when over 30% of transactions need data not known before they start, since a pre-ordered scheme must read ahead of time; batch epochs near 10 ms. [own: 10 ms epochs follow the batching cadence of ordering layers]

## Failure modes
- Replica divergence. Detect it with periodic per-partition state checksums compared across replicas.
- Sequencer stall. Detect it with epoch lag and batch queue depth.
## Alternatives
- Two-phase commit or sagas, covered by other cards; none in tree.
- Single database transactions in db-postgres.
- Deterministic database engine; none in tree.
