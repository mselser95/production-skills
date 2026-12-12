---
id: distributed-commit-protocols
cite: paper:consensus-on-transaction-commit
evidence: strong
thresholds: derived
decision: whether an atomic commit across several databases uses two-phase commit, a consensus-replicated commit, or no atomic commit at all
tools: none
related: cross-service-transactions, isolation-level-choice, consensus-when-you-need-it, idempotency-and-retries, deterministic-transaction-ordering
---
## When
Preconditions: One transaction must change data in two or more databases you operate, each database supports a prepare step, and you know the coordinator's round trip to every participant and its log sync time. [own: prepare support and the two latencies size the protocol]
Scale: From its own prepare a participant holds locks for about one round trip to the coordinator plus two log syncs (the coordinator's decision and its own commit) beyond a local commit, plus the wait for the slowest other participant; on one hot row that caps throughput near 1 / hold time (RTT 1 ms and 1 ms syncs gives about 3 ms, so roughly 330 commits per second per row). [own: arithmetic on one message round trip and two syncs]
## Choose
- Use two-phase commit only when all participants are databases under your control, the transactions are short and the rows are not hot; the participants vote, the coordinator logs the decision, then they finish. [own: restricts the protocol to where its locking cost is bounded]
- Use the prepare facility of the engine itself (a prepared transaction in the first named engine, XA in the second) and set the cap on prepared transactions above zero, since the first engine's default disables it. [own: the feature must be enabled before use]
- Run a recovery job that lists in-doubt (prepared, undecided) transactions, asks the coordinator log for the outcome, and commits or aborts each; alert on any older than your lock-hold budget. [own: a coordinator crash leaves prepared locks until someone decides]
- Replicate the coordinator's decision log by consensus when a stuck coordinator is unacceptable: commit then needs a majority and survives its failure. [cite: paper:consensus-on-transaction-commit]
- Prefer a saga with an outbox (see cross-service-transactions) when participants are services, hold locks across human or network waits, or cross regions; accept visible intermediate states. [own: avoids holding locks across slow hops]
- Where the only need is a database write plus a message, use the outbox in one local transaction and never 2PC with the broker. [own: this removes the external coordinator entirely]
- Count the coordinator's log as durable state: a coordinator embedded in a stateless application instance makes that instance stateful, and a cross-engine transaction manager cannot see deadlocks across engines or use snapshot-based serializable checks, while one dead participant fails the whole commit. [cite: ddia1:ch09 §Limitations of distributed transactions]
## Avoid
- Two-phase commit over a link or participant with unbounded latency. [own: lock hold time becomes unbounded]
- Heuristic commit or abort by an operator without recording it. [own: participants can end up with different outcomes]
- Three-phase commit as a fix for blocking: it assumes bounded message delay and no partitions, so on a real network a slow node is indistinguishable from a dead one and participants can decide differently; use consensus-backed commit instead. [own: the extra phase removes blocking only under timing assumptions a network does not give]
- Prepared transactions left to accumulate. [own: they hold locks and block vacuum or log truncation]
## Trade-offs
Atomic commit hides intermediate states and costs two rounds, held locks and a blocking window if the coordinator dies between phases; consensus-backed commit removes the blocking at the price of a majority round and more infrastructure; a saga gives availability and exposes intermediate states. Reverse from 2PC to a saga when hold time x row rate approaches 1 (contention) or in-doubt incidents recur.

Reversal trigger: Replace two-phase commit with consensus-replicated commit when coordinator blocking exceeds 1 stall per month, or avoid atomic commit when over 20% of transactions cross 3 or more databases. [own: one coordinator stall a month is an outage for locked rows]

## Failure modes
- Coordinator crash between phases leaves participants in doubt. Detect with the count and age of prepared transactions per participant.
- Participant slows or dies after voting. Detect with prepare-to-decision latency p99 against the hold budget.
- Heuristic outcomes disagree across participants. Detect with a reconciliation check after every incident and an operator log.
## Alternatives
- Single database holding both entities, built with db-postgres (the module does not enable prepared transactions).
- Prepared transactions with an external transaction manager, on the db-mysql engine; the module ships no transaction manager.
- Saga with outbox, see cross-service-transactions; none in tree as a module.
- Distributed SQL with built-in atomic commit: none in tree.
