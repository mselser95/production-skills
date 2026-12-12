---
id: actor-isolation-and-supervision
cite: paper:making-reliable-distributed-systems
evidence: moderate
thresholds: derived
decision: whether concurrent work is structured as isolated actors with mailboxes and supervisors, or as shared state guarded by locks, and how overload is handled when mailboxes are unbounded
tools: service-go, service-elixir
related: failfast-and-restart-masking, crash-only-design, staged-event-driven-concurrency, backpressure-and-overload
---
## When
Preconditions: The domain has many independent entities (sessions, devices, accounts) each with its own state and sequential rules, and a fault in one must not corrupt another. [own: isolation requires that no two entities share mutable memory]
Scale: More than 100000 concurrent entities per node, each mostly idle, where a thread per entity is too heavy. [own: assuming a native thread costs about a megabyte of stack]
## Choose
- Give each entity one actor that owns its state and processes one message at a time; the single-threaded rule replaces locks for that state. [cite: paper:making-reliable-distributed-systems]
- Arrange actors in a supervision tree where a parent restarts a failed child to a known initial state, and escalates when restarts repeat too fast. [cite: paper:making-reliable-distributed-systems]
- On restart, reload an actor's state from durable storage rather than from the failed instance, and treat in-memory state as a cache of it. [own: a crashed instance's memory cannot be trusted]
- Bound every mailbox, and decide the full-mailbox action per actor type: reject to the sender, drop oldest, or block the sender. [own: an unbounded mailbox converts overload into memory growth]
- Make messages self-contained and idempotent, since delivery across nodes can duplicate or be lost. [own: a retry after a lost acknowledgement repeats the message]
## Avoid
- Calling another actor synchronously from inside a handler in a cycle; two actors wait on each other forever. [own: circular waits are a deadlock whatever the primitive]
- Treating actor isolation as a transaction boundary; an operation over two actors is a distributed operation, see cross-service-transactions. [own: state changes in two mailboxes commit separately]
## Trade-offs
Isolation, simple per-entity reasoning and restart recovery cost message passing overhead, harder tracing of request paths, and hidden queues that mask overload until memory or latency fails. Reverse to shared memory with locks when most work is one short computation over a shared in-memory structure.

Reversal trigger: Go back to shared memory with locks when mailbox depth stays above 1000 messages per actor for 5 minutes, or a request path crosses more than 4 actor hops at p99 over its latency budget. [own: a mailbox of 1000 messages is about a second of backlog at 1 kHz]

## Failure modes
- Mailbox depth climbs and latency follows. Detect with mailbox length percentile and message age at dequeue.
- Restart storm. Detect with restart count per supervisor per minute.
- One hot actor serialises its entity. Detect with per-actor processing time share.
## Alternatives
- Goroutines with channels and bounded queues in service-go for per-entity workers.
- Thread pool with explicit work queues, see staged-event-driven-concurrency; none in tree for an actor runtime.
- Supervised single writer per piece of state on the BEAM, built with service-elixir: a crash restarts the writer, which refolds its state from the journal through the same path as a start, but the journal the template ships is an in-memory stand-in lost with its process, so a store crash rebuilds an empty ledger until a durable store is supplied; wins when per-entity serialisation and restart-on-crash are the design, and loses on a team with no BEAM operations, since the template adds a runtime, a pinned toolchain and a patch cadence.
