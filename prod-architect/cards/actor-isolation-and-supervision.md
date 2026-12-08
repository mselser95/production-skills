---
id: actor-isolation-and-supervision
cite: paper:making-reliable-distributed-systems
evidence: moderate
thresholds: derived
decision: whether concurrent work is structured as isolated actors with mailboxes and supervisors, or as shared state guarded by locks, and how overload is handled when mailboxes are unbounded
tools: service-go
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
- Run each unit of user logic in its own process and not several packed into one shared worker: a crash, a memory blow-up or a hang then points at one unit and the supervisor restarts only that unit, at the price of more processes and more hops between them; pack units together only where the measured hop cost exceeds what the isolation buys. [cite: paper:twitter-heron]
## Avoid
- Calling another actor synchronously from inside a handler in a cycle; two actors wait on each other forever. [own: circular waits are a deadlock whatever the primitive]
- Treating actor isolation as a transaction boundary; an operation over two actors is a distributed operation, see cross-service-transactions. [own: state changes in two mailboxes commit separately]
## Trade-offs
Isolation, simple per-entity reasoning and restart recovery cost message passing overhead, harder tracing of request paths, and hidden queues that mask overload until memory or latency fails. Reverse to shared memory with locks when most work is one short computation over a shared in-memory structure.
## Failure modes
- Mailbox depth climbs and latency follows. Detect with mailbox length percentile and message age at dequeue.
- Restart storm. Detect with restart count per supervisor per minute.
- One hot actor serialises its entity. Detect with per-actor processing time share.
## Alternatives
- Goroutines with channels and bounded queues in service-go for per-entity workers.
- Thread pool with explicit work queues, see staged-event-driven-concurrency; none in tree for an actor runtime.
