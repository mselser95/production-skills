---
id: distributed-commit-protocols
cite: paper:consensus-on-transaction-commit
evidence: strong
thresholds: derived
decision: whether an atomic commit across several databases uses two-phase commit, a consensus-replicated commit, or no atomic commit at all
tools:
related: cross-service-transactions, isolation-level-choice, consensus-when-you-need-it, idempotency-and-retries
---
## When
Preconditions: One transaction must change data in two or more databases you operate, each database supports a prepare step, and you know the coordinator's round trip to every participant and its log sync time. [own: prepare support and the two latencies size the protocol]
Scale: Locks are held from prepare until the decision arrives, about 2 x RTT + 2 x sync_ms longer than a local commit; on one hot row that caps throughput near 1 / hold time (RTT 1 ms and sync 1 ms gives about 250 commits per second per row). [own: arithmetic, two message rounds and two log syncs assumed]
## Choose
- Use two-phase commit only when all participants are databases under your control, the transactions are short and the rows are not hot; the participants vote, the coordinator logs the decision, then they finish. [own: restricts the protocol to where its locking cost is bounded]
- Use the prepare facility of the engine itself (a prepared transaction in the first named engine, XA in the second) and set the cap on prepared transactions above zero, since the first engine's default disables it. [own: the feature must be enabled before use]
- Run a recovery job that lists in-doubt (prepared, undecided) transactions, asks the coordinator log for the outcome, and commits or aborts each; alert on any older than your lock-hold budget. [own: a coordinator crash leaves prepared locks until someone decides]
- Replicate the coordinator's decision log by consensus when a stuck coordinator is unacceptable: commit then needs a majority and survives its failure. [cite: paper:consensus-on-transaction-commit]
- Prefer a saga with an outbox (see cross-service-transactions) when participants are services, hold locks across human or network waits, or cross regions; accept visible intermediate states. [own: avoids holding locks across slow hops]
- Where the only need is a database write plus a message, use the outbox in one local transaction and never 2PC with the broker. [own: this removes the external coordinator entirely]
## Avoid
- Two-phase commit over a link or participant with unbounded latency. [own: lock hold time becomes unbounded]
- Heuristic commit or abort by an operator without recording it. [own: participants can end up with different outcomes]
- Prepared transactions left to accumulate. [own: they hold locks and block vacuum or log truncation]
## Trade-offs
Atomic commit hides intermediate states and costs two rounds, held locks and a blocking window if the coordinator dies between phases; consensus-backed commit removes the blocking at the price of a majority round and more infrastructure; a saga gives availability and exposes intermediate states. Reverse from 2PC to a saga when hold time x row rate approaches 1 (contention) or in-doubt incidents recur.
## Failure modes
- Coordinator crash between phases leaves participants in doubt. Detect with the count and age of prepared transactions per participant.
- Participant slows or dies after voting. Detect with prepare-to-decision latency p99 against the hold budget.
- Heuristic outcomes disagree across participants. Detect with a reconciliation check after every incident and an operator log.
## Alternatives
- Single database holding both entities, built with db-postgres (the module does not enable prepared transactions).
- Prepared transactions with an external transaction manager, on the db-mysql engine; the module ships no transaction manager.
- Saga with outbox, see cross-service-transactions; none in tree as a module.
- Distributed SQL with built-in atomic commit: none in tree.
