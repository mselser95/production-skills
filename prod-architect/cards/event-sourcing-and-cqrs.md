---
id: event-sourcing-and-cqrs
cite: ddia2:ch03
edition: 2e
evidence: moderate
thresholds: derived
decision: whether state is stored as an append-only log of events with derived read models, or as current-state rows
tools: db-postgres, broker-kafka
related: change-data-capture, replicated-state-machine-scope, derived-data-and-reprocessing, idempotency-and-retries, audit-trail-privacy-and-erasure, data-model-choice, essential-state-and-accidental-complexity
---
## When
Preconditions: A business need exists to answer what happened and in what order (audit, replay, temporal queries), and the team can version event schemas and rebuild projections. [own: the need justifies the permanent cost of schema versioning]
Scale: Loading an aggregate costs events x apply time, so with apply time a (microseconds) and a load budget b (ms), snapshot every N = b x 1000 / a events; for example a 50 microsecond apply and a 20 ms budget gives N = 400. [own: load time equals events times apply time, solved for N]
## Choose
- Start with current-state rows plus an append-only history table; adopt full event sourcing only when replay becomes a product need. [own: the history table gives audit at a fraction of the cost] [tools: db-postgres]
- When sourcing, make the event log the single write path: one transaction appends events with an expected stream version, which gives optimistic concurrency. [own: a version check rejects a write based on a stale read] [tools: db-postgres]
- Write events as past-tense facts with a schema version; evolve them additively or by upcasting on read. [own: old events are never rewritten, so readers must cope with old shapes]
- Build read models as separate disposable tables; budget a rebuild time of events / replay rate, and measure the replay rate on production-sized data. [own: rebuild time is the cost of a projection bug] [tools: db-postgres]
- Publish events through a log broker via an outbox written in the same transaction, never by dual write. [cite: paper:queues-databases] [tools: broker-kafka]
- Snapshot every N events with N from the Scale-line formula, and recompute N when apply time changes. [own: keeps load time within the stated budget]
## Avoid
- Editing past events; correct with a compensating event. [own: edits break replay determinism and audit]
- Using the event store as a generic queue for unrelated consumers without schemas. [own: couples every consumer to the producer's internals]
- Splitting command and query models for a plain CRUD screen. [own: adds lag and code with no read benefit]
- Validation that runs after the event is stored: a log consumer cannot reject an event already published, so run every check that can fail before the append, or split the action into a tentative event and a later confirmation event that an asynchronous validator emits. [cite: ddia1:ch11]
## Trade-offs
Buys audit, replay and independent read models; costs eventual consistency between write and read sides, schema versioning for the life of the data, and harder deletion (see audit-trail-privacy-and-erasure). Reverse when events are almost never read for history and rebuild time exceeds your recovery objective.

Reversal trigger: Return to current-state rows when replaying an aggregate takes over 1 s without snapshots or fewer than 2 read models use the log. [own: one second of replay breaks request budgets without snapshots]

## Failure modes
- Projection lag shows stale pages. Detect with projection offset behind log head, alerting at your staleness budget.
- A poison event stops a projector. Detect with a stuck offset and an error counter on one event id.
- Schema drift breaks replay. Detect with a CI job replaying the full log against current code.
## Alternatives
- Current-state tables with history trigger, built with db-postgres.
- Log broker as the transport, built with broker-kafka.
- Workflow engine state, see durable-workflow-execution; none in tree as a module.
