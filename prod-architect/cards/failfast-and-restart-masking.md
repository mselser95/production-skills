---
id: failfast-and-restart-masking
cite: paper:why-do-computers-stop
evidence: strong
thresholds: derived
decision: whether a component that detects an internal error stops immediately and lets a peer or a restart take over, or tries to continue in a possibly corrupt state
tools: infra-kubernetes, db-postgres
related: reliability-and-fault-tolerance-budgeting, crash-only-design, incident-class-triage-and-prevention, fault-injection-in-production, actor-isolation-and-supervision, circuit-breaker-and-bulkhead-isolation
---
## When
Preconditions: The component has a supervisor that restarts it or a standby that takes over, its durable state lives in a store with transactions or a log, and you can say what an inconsistent internal state would cost. [own: stopping is only safe with a takeover path]
Scale: Failfast pays when restart or takeover completes well inside the availability budget, for example under 30 s against 43 minutes of allowed downtime per month at 99.9 %. [own: 30 days x 1440 min x 0.001 is about 43 min]
## Choose
- Build modules that either work correctly or stop at once on any detected inconsistency, so a fault never spreads as bad data. [cite: paper:why-do-computers-stop]
- Expect most production software faults to be transient (timing, load, rare interleavings) and therefore to vanish on retry or restart; design the recovery path around that. [cite: paper:why-do-computers-stop]
- Pair a primary with a standby that holds enough state to resume, and make takeover automatic, so a crashed primary costs seconds rather than a page and a manual restart. [cite: paper:why-do-computers-stop] [tools: db-postgres]
- Wrap the state changes in transactions so a stopped process leaves either the old state or the new one, never a half update. [cite: paper:why-do-computers-stop]
- Treat operations and configuration as a first-class outage cause: automate routine procedures and keep the operator interface simple, since human actions cause a large share of outages. [cite: paper:why-do-computers-stop]
- Let the orchestrator restart a process that fails its liveness check, and alert on restart rate rather than on each restart. [own: single restarts are noise, a rising rate is signal] [tools: infra-kubernetes]
- Keep the normal-case code of a worker separate from the code that decides what to do when it fails: the worker aborts on anything unexpected and a distinct supervisor owns the restart policy. [cite: paper:making-reliable-distributed-systems]
## Avoid
- Catch-all error handlers that log and continue after an invariant check fails. [own: continuing spreads the corruption to durable state]
- Restart loops for a deterministic bug; a fault that reproduces on every start needs a rollback, not more restarts. [own: a deterministic fault survives every restart]
- A standby that shares the primary's power, network or deployment batch. [own: shared fate turns two failures into one]
## Trade-offs
Failfast plus restart turns many faults into short, bounded outages and keeps data clean, at the cost of visible restarts and the need for a supervisor and standby. Limping along keeps the process up but risks silent corruption that costs far more later. Reverse toward local recovery (retry inside the process) only for an error that is known transient and touches no shared state, such as one timed-out read.

Reversal trigger: Add a restart backoff when a component restarts more than 5 times in 10 minutes, and stop masking with restarts when a supervisor restart rate stays above 1 per hour. [own: five restarts in ten minutes is a crash loop by orchestrator defaults]

## Failure modes
- Crash loop on a deterministic bug. Detect with restarts per pod per 10 minutes and back-off state; page when it exceeds 3.
- Standby not caught up at takeover, losing recent work. Detect with replication lag at the moment of failover.
- Failfast check too strict, stopping on harmless conditions. Detect with restart cause histogram per check.
## Alternatives
- Supervisor restart plus durable state in a transactional store, built with infra-kubernetes and db-postgres: wins for stateless services.
- Synchronous standby with automatic failover, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): wins for the stateful core.
- Hardware process pairs with checkpointed memory: none in tree.
