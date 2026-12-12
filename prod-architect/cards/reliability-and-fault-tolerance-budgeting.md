---
id: reliability-and-fault-tolerance-budgeting
cite: ddia2:ch02
edition: 2e
evidence: moderate
thresholds: derived
decision: where to spend a finite reliability budget (redundancy, rollout safety, degradation paths) given the faults that actually cost you availability
tools: infra-kubernetes
related: durability-and-recovery, backpressure-and-overload, deployment-substrate-choice, configuration-and-safe-rollout, incident-class-triage-and-prevention, maintainability-requirements-as-checks, cell-based-blast-radius, failfast-and-restart-masking, fault-injection-in-production, slo-error-budget-alerting
---
## When
Preconditions: You have an incident history of at least a few quarters classified by trigger (deploy, configuration, dependency, capacity, hardware), the minutes lost per class, and a recovery time you have demonstrated in a drill. [own: spending needs measured loss per class]
Scale: Allowed downtime is (1 - availability) x window: 99.9% over 30 days (43200 minutes) is 43.2 minutes and 99.99% is 4.32 minutes, shorter than most human response times, so only automated recovery can meet it. [own: arithmetic on a 30-day month]
## Choose
- Bound the blast radius by giving each key or customer its own small replicated cell, placed close to the clients that use it, so one failure reaches a known fraction of customers. [cite: paper:millions-of-tiny-databases]
- Count operator actions and configuration among the main outage causes and budget automation for them, not only hardware redundancy. [cite: paper:why-do-computers-stop]
- Rank classes by minutes lost and fund the largest first; if most minutes come from changes you shipped, rollout safety and one-step rollback beat extra replicas. [cite: paper:what-bugs-cause-production-cloud-incidents]
- Treat configuration as code with the same review and staged rollout, since configuration faults are common and hit all replicas at once. [cite: paper:empirical-study-configuration-errors]
- Compute the ceiling from the dependency chain: serial dependencies multiply, so ten at 99.9% give 0.999^10, about 99.0%. [own: product rule, which assumes the failures are independent]
- Give each stateful and stateless component one redundant copy in a separate failure domain before adding a second layer of any other protection; run replicas with probes and spread rules. [own: placement in separate domains is what breaks correlation] [tools: infra-kubernetes]
- For a majority-quorum group use 3 zones, so one zone loss leaves 2 of 3; two zones can lose the majority with one zone. [own: a majority of three members is two]
- Run drills on a cadence the team can keep (node kill, zone removal, a dependency slowed to several times its p99) and record time to recover against the promise. [own: a drill counts only if it recurs and is measured]
- Write, per dependency, what the product does without it, and test that path. [own: an untested degradation path is an assumption]
## Avoid
- Quoting a dependency vendor's availability as your own; yours is at most the product of the chain. [own: follows from the product rule in the Choose list]
- Redundancy that shares a failure domain, such as two replicas on one host or one shared control plane. [own: correlated failure invalidates the product of independent probabilities]
- A recovery procedure nobody has run. [own: an unrun procedure has unknown duration and unknown defects]
## Trade-offs
Each further nine cuts allowed downtime by 10 times but needs another failure domain or more automation; compare the cost with the money lost per minute of downtime times the minutes saved. Reverse the allocation each quarter from the new incident ranking.

Reversal trigger: Shift spend to the fault class that costs the most downtime when it exceeds 40% of outage minutes over a quarter. [own: 40 percent of outage minutes is the single biggest lever]

## Failure modes
- Correlated failure: all replicas fail together. Detect by checking replica placement over zones and by simultaneous restarts.
- Failover works on paper only. Detect with drill results: measured time to recover versus the promise.
- Retry storms amplify a partial outage. Detect with request rate to the dependency over client rate; each retry layer multiplies load by up to its attempt count.
## Alternatives
- Cluster scheduler restarts and probes, built with infra-kubernetes (the module's example workload sets probes; zone spread is yours to add).
- Multi-zone provisioning as code, built with infra-terraform (the module carries no zone logic today).
- Manual runbooks on fixed hosts, built with infra-ansible.
