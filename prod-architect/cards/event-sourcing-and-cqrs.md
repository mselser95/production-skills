---
id: event-sourcing-and-cqrs
cite: ddia2:ch03
edition: 2e
evidence: moderate
thresholds: derived
decision: whether state is stored as an append-only log of events with derived read models, or as current-state rows
tools: db-postgres, broker-kafka
related: change-data-capture, replicated-state-machine-scope, derived-data-and-reprocessing, idempotency-and-retries
---
## When
Preconditions: A business need exists to answer "what happened and in what order" (audit, replay, temporal queries), and the team can write versioned event schemas and rebuild projections. [own: need-first precondition, a judgement call of this card]
Scale: Worth it when history matters on more than 20% of queries or regulation needs a full trail; aggregates with over 10000 events per stream need snapshots. [own: planning figures, a judgement call of this card]
## Choose
- Keep current-state rows plus an append-only history table first; adopt full event sourcing only when replay becomes a product need. [own: cheaper first step, a judgement call of this card] [tools: db-postgres]
- If sourcing, the event log is the single write path: one transaction appends events with an expected stream version, which gives optimistic concurrency. [own: version check design, a judgement call of this card] [tools: db-postgres]
- Events are facts in the past tense with a schema version; changes are additive or via upcasting on read. [own: evolution rule, a judgement call of this card]
- Build read models (projections) as separate, disposable tables, rebuilt from the log at a measured rate; plan for a rebuild under 4 hours. [own: rebuild budget figure, a judgement call of this card] [tools: db-postgres]
- Publish events through a log broker via outbox, never by dual write. [cite: paper:all-aboard-databus] [tools: broker-kafka]
- Snapshot every N events (N near 500 to 1000) so loading an aggregate stays under 50 ms. [own: planning figures, a judgement call of this card]
## Avoid
- Editing past events; correct with a compensating event. [own: immutability rule, a judgement call of this card]
- Using the event store as a generic queue for unrelated consumers without schemas. [own: coupling, a judgement call of this card]
- Separating command and query models for a CRUD screen. [own: unneeded complexity, a judgement call of this card]
## Trade-offs
Buys audit, replay and independent read models; costs eventual consistency between write and read sides, schema versioning for the life of the data, and harder deletion. Reverse when more than half of the events are never read for history and rebuilds take longer than the budget.
## Failure modes
- Projection lag makes users see stale pages. Detect with projection offset behind log head, alert over 5 s.
- Poison event stops a projector. Detect with a stuck offset and an error counter on one event id.
- Schema drift breaks replay. Detect with a replay test of the full log in CI against the current code.
## Alternatives
- Current-state tables with history trigger, built with db-postgres.
- Log broker as the transport, built with broker-kafka.
- Workflow engine state, see durable-workflow-execution; none in tree as a module.
