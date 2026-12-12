---
id: crash-only-design
cite: paper:crash-only-software
evidence: moderate
thresholds: derived
decision: whether a component has separate clean-shutdown and startup paths, or treats every stop as a crash and every start as recovery, so the recovery path is the one tested daily
tools: infra-kubernetes, db-postgres, broker-sqs, service-cpp, service-dotnet, service-elixir, service-java, service-kotlin, service-php, service-ruby, service-scala
related: durability-and-recovery, failfast-and-restart-masking, idempotency-and-retries, actor-isolation-and-supervision
---
## When
Preconditions: The component's durable state can live outside its process (a database, a log, a queue), and its callers can retry requests with a timeout. [own: both are needed to restart without loss]
Scale: Worth enforcing for any service restarted more than once a week by deploys, autoscaling or node rotation, which is most services on an orchestrator. [own: frequent restarts make shutdown code a hot path] Numeric bar: more than 1 restart per week. [own: weekly restarts exercise recovery often enough to keep it correct]
## Choose
- Give the component one way to stop, killing it, and one way to start, recovering; drop the separate clean-shutdown path so recovery is exercised on every restart. [cite: paper:crash-only-software]
- Keep all state that must survive in dedicated stores built to survive crashes, and keep only soft state in the process. [cite: paper:crash-only-software] [tools: db-postgres]
- Make requests carry a timeout and be safe to retry, so a caller handles a restarted callee the same way it handles a slow one. [cite: paper:crash-only-software]
- Use leases for any resource a component holds, so a crashed holder releases it by expiry without a cleanup step. [cite: paper:crash-only-software]
- Hand long work to a queue with visibility timeouts, so a killed worker's task becomes visible again and another worker picks it up. [own: the queue redelivers what the crash dropped] [tools: broker-sqs]
- Test recovery by killing instances at random in staging and on a schedule in production. [own: an untested recovery path rots silently] [tools: infra-kubernetes]
## Avoid
- Shutdown hooks that flush buffered writes; a crash skips them and the buffered data is lost. [own: kill -9 never runs the hook]
- Long, ordered startup sequences that block on peers; a mass restart then deadlocks. [own: every node waits on another node]
- In-process caches that the service needs to be correct, rather than only fast. [own: a crash empties them and correctness goes too]
## Trade-offs
Crash-only design makes restarts cheap and recovery well exercised, at the cost of moving all durable state out of the process and making every request retryable. A graceful-shutdown path can save a little work in flight but splits behaviour into a path tested often and one tested rarely. Reverse only for a component with expensive in-memory state that cannot be externalised, and then measure its recovery time as an SLO.

Reversal trigger: Keep a clean-shutdown path only when startup recovery exceeds 30 s and the restart rate is under 1 per week; otherwise keep every stop a crash. [own: 30 s of recovery is long enough that users notice every restart]

## Failure modes
- Lost writes buffered in memory at kill. Detect with a kill test that compares acknowledged writes to stored writes.
- Recovery time grows with data size until restarts breach the SLO. Detect with startup-to-ready duration per release.
- Lease too long, so a crashed holder blocks others. Detect with time from holder death to lease reacquisition.
## Alternatives
- Stateless pods with state in a database, built with infra-kubernetes and db-postgres: wins for request-serving services.
- Queue with visibility timeout for background work, built with broker-sqs: wins for long tasks.
- Process with graceful drain and checkpoint on shutdown: none in tree; wins only for large in-memory state.
- Recovery as part of boot in the service templates (service-cpp, service-dotnet, service-elixir, service-java, service-kotlin, service-php, service-ruby, service-scala): each rebuilds its ledger and idempotency window from the journal before the first command, so a restart is the same path as a start; their READMEs say recovery is proven against an in-memory or injected journal only, so a durable store, a journal larger than memory and a torn tail are yours to test.
