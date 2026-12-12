---
id: autoscaling-and-resource-limits
cite: paper:autopilot
evidence: moderate
thresholds: derived
decision: whether container resource requests, limits and replica counts are set by hand, or recommended and applied automatically from observed usage
tools: infra-kubernetes, service-go
related: load-parameters-and-scaling-path, deployment-substrate-choice, cold-start-and-image-distribution, queue-backlog-based-worker-scaling, queueing-utilisation-and-littles-law
---
## When
Preconditions: Services run on a shared orchestrator with per-container requests and limits, you keep at least a few days of per-container usage history, and you can tolerate occasional restarts when limits change. [own: changing vertical limits usually restarts the container]
Scale: Worth automating once you run more than about 20 services or once measured slack (reserved minus used) exceeds 30 % of the reserved capacity. [own: 30 % slack on 100 cores wastes 30 cores]
## Choose
- Set container limits from a recommender that looks at a window of past usage, typically a high percentile of usage over that window, instead of a number an engineer guessed at launch. [cite: paper:autopilot]
- Size memory more conservatively than CPU, because running out of memory kills the task while running out of CPU only slows it. [cite: paper:autopilot]
- Combine vertical scaling of each replica with horizontal scaling of the replica count, and do not let both react to the same signal at once. [own: two loops on one signal oscillate] [tools: infra-kubernetes]
- Let engineers opt out per service with an explicit fixed setting, and track which services opted out. [own: some services need fixed sizing]
- Make startup cheap and fast so horizontal scale-out lands before the load peak passes. [own: slow starts make scale-out arrive late]
- Expect reduced slack and fewer out-of-memory kills when automation replaces hand-set limits across a fleet. [cite: paper:autopilot]
## Avoid
- Scaling on CPU for a service bounded by a downstream connection pool or a lock; more replicas add contention, not throughput. [own: replicas do not raise a shared bottleneck] [tools: service-go]
- Memory limits set at the average; a periodic peak then kills the container every cycle. [own: the average sits below every peak]
- Autoscaling a stateful service that rebalances data on every replica change. [own: each change triggers costly data movement]
```yaml
apiVersion: autoscaling.k8s.io/v1
kind: VerticalPodAutoscaler
metadata:
  name: orders-api
spec:
  targetRef:
    apiVersion: apps/v1
    kind: Deployment
    name: orders-api
  updatePolicy:
    updateMode: "Auto"
  resourcePolicy:
    containerPolicies:
      - containerName: "*"
        controlledResources: ["memory"]
```
## Trade-offs
Recommenders cut reserved-but-unused capacity and out-of-memory kills, at the cost of restarts when limits change and trust in an automated system. Hand-set limits are predictable but drift from reality as code and traffic change. Reverse toward fixed sizing for latency-critical services where a restart is costly; reverse toward automation when slack or memory kills grow quarter over quarter.

Reversal trigger: Return to hand-set limits when automatic limit changes cause more than 1 unplanned restart per service per week, or when recommendations stay within 10% of the hand-set value for a quarter. [own: a restart a week per service is the point where owners disable the recommender]

## Failure modes
- Out-of-memory kills after a recommender lowered a limit. Detect with OOM kills per service after each recommendation change.
- Horizontal and vertical loops fight. Detect with replica count and request changes per hour per service.
- Recommender blind to a monthly peak outside its window. Detect by comparing the window length with the longest known usage cycle.
## Alternatives
- Vertical and horizontal autoscalers on the orchestrator, built with infra-kubernetes: wins for stateless services.
- Fixed requests sized from a load test, set in the service's deploy config with infra-kubernetes: wins for latency-critical services.
- Fleet-wide machine-learning recommender: none in tree.
