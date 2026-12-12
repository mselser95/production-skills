---
id: gray-failure-and-differential-observability
cite: paper:gray-failure
evidence: moderate
thresholds: derived
decision: where health is judged: by a component's own checks and a central monitor, or by the components that depend on it, so a node that looks healthy to its monitor but fails its users is taken out
tools: infra-kubernetes, service-go
related: failure-detection-and-timeouts, observability-from-day-one, load-balancing-strategy, trace-sampling-and-context-propagation
---
## When
Preconditions: You run a fleet where a node can be partly broken (slow disk, one bad link, a stuck thread pool) while its heartbeat and health endpoint still answer, and callers can report per-peer error and latency. [own: partial breakage is what heartbeats miss]
Scale: Matters once a fleet has more than about 10 nodes behind a balancer, where one degraded node can sit at a few percent of traffic for hours unnoticed; at 50 nodes, one bad node is 2 % of requests. [own: 1 / 50 is 2 %]
## Choose
- Expect failures in which the failure detector sees a healthy component while the applications using it see errors or slowness, and design for that gap. [cite: paper:gray-failure]
- Judge health from the vantage point of the callers: aggregate per-peer error rates and latency reported by clients, not only the node's own probe. [cite: paper:gray-failure]
- Make the health endpoint exercise the real dependency path (a cheap read through the same pool and disk) instead of returning a constant. [own: a constant endpoint proves only the process] [tools: service-go]
- Use outlier ejection at the balancer: remove a node whose error rate or latency is far worse than its peers, with a cap on how many nodes can be ejected at once. [own: the cap stops a shared fault from ejecting every node]
- Feed the same caller-side signals into the orchestrator's readiness, so a node that fails its users stops getting traffic before a human sees the graph. [own: readiness removes the node from traffic automatically] [tools: infra-kubernetes]
- Watch for degraded states that persist and spread: a slow node can trigger retries and timeouts that move the problem to its neighbours. [cite: paper:gray-failure]
- Put a performance fault in the fault model next to the crash: a component that keeps answering at a fraction of its normal rate. Record a throughput baseline per component so that a slowdown is measured against its own normal, not against a fixed up or down verdict. [cite: paper:fail-stutter-fault-tolerance]
## Avoid
- Liveness checks that restart a process when a downstream dependency is slow; it turns one slow dependency into a fleet of restarting pods. [own: restarts do not fix the remote cause]
- Health signals averaged across the fleet only; the mean hides one bad node. [own: one node in 50 barely moves the mean]
- Ejection with no cap, which can drain the whole pool during a shared incident. [own: every node looks bad when the shared dependency is bad]
## Trade-offs
Caller-side health finds partial failures that self-checks miss, at the cost of collecting per-peer metrics and tuning ejection thresholds to avoid flapping. Self-reported health is cheap and simple but misses exactly the failures that last longest. Reverse toward simpler checks only for tiny fleets where an operator watches every node; tighten when post-incident reviews find a node that was bad for longer than the detection target.

Reversal trigger: Add dependent-side health checks when a component shows over 5% client-side errors while its own monitor reports healthy for 5 minutes. [own: a twentieth of requests failing is a clear signal above noise]

## Failure modes
- Node degraded for hours while its probe passes. Detect with per-node error rate and p99 latency compared with the fleet median, alerting at 3x.
- Ejection flaps a node in and out. Detect with ejections per node per hour.
- A shared dependency makes all nodes look bad and ejection empties the pool. Detect with the ejected fraction against the cap and an alert when the cap is reached.
## Alternatives
- Readiness probes that touch real dependencies plus balancer outlier ejection, built with infra-kubernetes: wins for most fleets.
- Client libraries that report per-peer health and pick peers, built with service-go: wins for internal RPC meshes.
- Central failure detector with heartbeats only: none in tree; misses gray failures.
