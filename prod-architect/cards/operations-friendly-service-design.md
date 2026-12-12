---
id: operations-friendly-service-design
cite: paper:designing-deploying-internet-scale-services
evidence: anecdotal
thresholds: derived
decision: which operability properties a service is designed with from the first release (automated recovery, degradation switches, admission control, staged deploys with rollback) rather than added after incidents
tools: infra-kubernetes, infra-terraform, service-go
related: observability-from-day-one, configuration-and-safe-rollout, rate-limiting-and-admission-control, slo-error-budget-alerting
---
## When
Preconditions: The service will be run by a small on-call rotation rather than its authors at their desks, and you can list its dependencies and which features are optional under load. [own: optional features are what a degradation switch turns off]
Scale: Apply from the first production release of any service expected to run past 6 months or behind more than 1 on-call engineer; the cost of each property rises once callers depend on current behaviour. [own: retrofitting a limit later changes behaviour callers rely on]
## Choose
- Assume every component will fail and design so that a failure of any one server is handled automatically, without an operator. [cite: paper:designing-deploying-internet-scale-services]
- Automate every routine operational procedure, because manual steps done under pressure are a major source of outages. [cite: paper:designing-deploying-internet-scale-services] [tools: infra-terraform]
- Build a switch that sheds non-critical load or features quickly during a crisis, and test it before it is needed. [cite: paper:designing-deploying-internet-scale-services]
- Control admission at the entry point so the service refuses work it cannot finish, instead of accepting everything and failing slowly. [cite: paper:designing-deploying-internet-scale-services]
- Deploy in stages to a small fraction of capacity first and keep a tested rollback, so a bad version reaches few users. [cite: paper:designing-deploying-internet-scale-services] [tools: infra-kubernetes]
- Write the runbook as code paths with names an on-call engineer can run (drain, disable, replay), not as prose steps. [own: named commands are tested, prose drifts] [tools: service-go]
- Keep the unit of resource accounting equal to the unit of failure, one process per logical task, so per-task CPU, memory and logs can be read without sampling inside a shared process and an on-call engineer can attribute a slowdown without the author. [cite: paper:twitter-heron]
## Avoid
- Recovery that needs the original author to be awake. [own: author availability is not an SLO input]
- Optional features that share a thread pool, connection pool or quota with the critical path and cannot be turned off separately. [own: shared pools spread load from optional to critical]
- A rollback path that has never been exercised on the current schema. [own: forward-only migrations make rollback fail silently]
## Trade-offs
Designing for operations costs time before launch: switches, admission control, deploy stages and automation each need code and tests. Skipping them ships sooner and pays later in pages and long incidents. Reverse toward lighter operability only for internal tools with no availability target; tighten when on-call pages per week or mean time to mitigate rise for two months.

Reversal trigger: Add a degradation switch when a dependency outage lasts over 5 minutes at least once a quarter; remove a switch not used for 4 quarters. [own: four unused quarters means the switch is untested rot]

## Failure modes
- Degradation switch exists but fails when flipped. Detect with a scheduled exercise that flips it in production at low traffic and checks the expected drop.
- Admission control missing on a new entry point. Detect with an inventory of routes lacking a concurrency or rate limit.
- Manual step reintroduced into the deploy. Detect with deploys that required a human action per month.
## Alternatives
- Orchestrated rolling and canary deploys with readiness checks, built with infra-kubernetes: wins for most services.
- Declarative infrastructure with reviewed plans, built with infra-terraform: wins for the environment the service runs in.
- Runbooks kept as wiki prose: none in tree; loses under pressure.
