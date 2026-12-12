---
id: declarative-reconciliation-controllers
cite: paper:borg-omega-kubernetes
evidence: moderate
thresholds: derived
decision: whether a platform component acts on commands or continuously reconciles observed state toward a declared desired state, and how many schedulers share cluster state
tools: infra-kubernetes
related: deployment-substrate-choice, infrastructure-as-code-boundaries, configuration-and-safe-rollout, two-level-vs-distributed-scheduling
---
## When
Preconditions: Workloads are described as data in a store with a watch interface, and you can list which components change the same objects. [own: shared objects are where conflicts occur]
Scale: Reconciliation pays when more than 10 workloads change per day or nodes fail at least weekly, since manual repair then never catches up. [own: planning figure assuming repairs cost minutes of attention each]
## Choose
- Store desired state as objects and let independent controllers loop: read the observed state, compute the difference, act, repeat. [cite: paper:borg-omega-kubernetes] [tools: infra-kubernetes]
- Make each controller level-triggered, driven by the current difference and not by a missed event, so a restart recovers by reading state. [own: an edge-triggered handler loses any event dropped during its downtime]
- When several schedulers must run in parallel, give them a shared view of state and commit with optimistic checks that retry on conflict, as Omega did. [cite: paper:borg-omega-kubernetes] [cite: paper:omega]
- Group workloads by labels that queries select on, instead of a fixed hierarchy, so ownership overlaps can be expressed. [cite: paper:borg-omega-kubernetes]
- Give every workload instance its own network address so port allocation is not a scheduling concern. [cite: paper:borg-omega-kubernetes]
## Avoid
- Controllers that call each other directly: coordination goes through the stored objects. [own: a direct call couples availability and hides ordering]
- Imperative runbooks that edit live objects outside the declared source. [own: the next reconcile or apply reverts the edit]
## Trade-offs
Reconciliation heals drift at the cost of eventual action and hard-to-trace causality; commands are traceable and leave drift unrepaired.

Reversal trigger: Fall back to command-driven control when a reconcile loop takes over 30 s to converge a single resource or when more than 3 schedulers contend for the same state. [own: 30 s per resource is the edge of an operator's patience for convergence]

## Failure modes
- Controller fighting another over a field. Detect it with object update rate per writer and repeated reverts in audit logs.
- Reconcile backlog. Detect it with work queue depth and age per controller.
## Alternatives
- Cluster orchestration in infra-kubernetes.
- Provisioning plans applied by infra-terraform, convergent per run and not continuous.
- Config push by infra-ansible.
