---
id: queueing-utilisation-and-littles-law
cite: paper:little-queuing-formula
evidence: strong
thresholds: derived
decision: how to size concurrency limits, pools and queue bounds from arrival rate and time in system, and which utilisation ceiling a latency target allows
tools: service-go
related: merge-topology-direct-push-queue-or-pr, regression-test-selection-recall, stop-the-line-and-red-trunk-policy, backpressure-and-overload, queue-delay-target-and-drop-policy, latency-percentiles-and-slo-budgets, autoscaling-and-resource-limits, load-parameters-and-scaling-path, circuit-breaker-and-bulkhead-isolation
---
## When
Preconditions: You know the arrival rate in requests per second, the mean and tail time a request spends in the service (queue plus work), whether load is open (arrivals ignore your speed) or closed (a fixed set of callers wait for answers), and a latency target. [own: the law needs a long-run average, so both rate and time must be measured over the same window]
Scale: In-flight work equals arrival rate times time in system: 500 requests per second at 0.2 s is 100 in flight. For one server with random (Poisson) arrivals and exponentially distributed service times, the mean wait grows as utilisation over one minus utilisation, in units of service time: 0.5 gives 1, 0.8 gives 4, 0.9 gives 9, 0.95 gives 19. [own: 500 x 0.2 = 100, and 0.9 / 0.1 = 9, assuming Poisson arrivals, exponential service and one server]
## Choose
- Size every pool, semaphore and connection limit from the law: limit = peak arrival rate x time in system x headroom, with headroom 2 as the repository default; a limit below rate x time makes a queue form, a limit far above it only hides overload. [cite: paper:little-queuing-formula]
- Pick the utilisation ceiling from the latency target, not from a habit: with a 20 ms service time and a mean wait budget of 40 ms the ratio must stay at or below 2, so utilisation at or below 0.67. [own: 0.67 / 0.33 = 2 and 2 x 20 ms = 40 ms]
- Correct the curve for your service times: with general service times the mean wait is multiplied by (1 + Cs squared) / 2, where Cs is the spread of service time divided by its mean and equals 1 for the exponential case; constant 20 ms jobs (Cs 0) wait half as long, and a heavy-tailed service with Cs 3 waits 5 times as long. [cite: paper:kleinrock-queueing-systems]
- Prefer one queue feeding several workers over a queue per worker: at utilisation 0.8 one server waits 4 service times, while 4 pooled servers wait about 0.75. [cite: paper:kleinrock-queueing-systems]
- Plan capacity so that the loss of one instance still leaves utilisation under the ceiling: with 4 equal instances at 0.67 each, losing one raises the survivors to 0.89. [own: 4 x 0.67 / 3 = 0.89, a figure that lands on the steep part of the curve]
- Measure with an open-loop generator whose arrivals never wait for answers and whose latency is timed from the scheduled arrival, then read the rate at which the tail leaves its target. [own: a closed-loop driver slows when the service slows and so reports the service's own pace as its capacity] [tools: service-go]
- Cap queues by waiting time, see queue-delay-target-and-drop-policy, and treat the waiting time as the signal that triggers shedding. [own: a length bound means different delays at different service rates]
## Avoid
- Autoscaling or alerting on a 90 percent utilisation target for a latency-critical path with a single server or a queue per worker; the exponential-service mean wait is then 9 service times, and the curve is steep enough that a small rise in load moves it far. [own: 0.9 / 0.1 = 9 under the stated assumptions]
- Applying the law to averages taken over a window with a burst or a ramp; the in-flight count and the rate must be taken over a stationary stretch. [cite: paper:little-queuing-formula]
- Reading a mean latency as the planning figure when the tail drives the target; size limits from the percentile you promise. [own: a pool sized for the mean queues exactly when the tail arrives]
## Trade-offs
A low ceiling buys short and stable waits and costs idle capacity: at 0.67 a third of the fleet is unused on purpose. A high ceiling is cheap until a burst, and then the wait grows without bound until load is shed. Lower the ceiling the first time the measured p99 at your current utilisation exceeds the target by more than the margin you set.

Reversal trigger: Cap utilisation at 70% for latency-sensitive pools, and add capacity when p99 queue wait exceeds the service time at 60% utilisation. [own: at 70 percent utilisation mean wait is about 2.3 service times]

## Failure modes
- The pool is smaller than rate x time and requests queue invisibly: detect with queue wait time per hop reported apart from service time, and alert when it exceeds a few service times.
- Capacity looks fine in a closed-loop test and fails in production: detect by comparing the load test's saturation rate with the rate at which production p99 first leaves its target.
- The ceiling holds with all instances and breaks with one down: detect by a game day that removes one instance and reads utilisation and p99.
## Alternatives
- Open-loop load sweep and soak of the Go template, built with service-go: wins for finding the saturation rate of one service; the template ships a placeholder baseline on purpose, so the number is yours to measure, and it names no autoscaling policy.
- Autoscaling on a utilisation or queue signal, see autoscaling-and-resource-limits; built with infra-kubernetes, whose README lists behaviour of the horizontal autoscaler under load as not proven.
- Admission control that refuses work above a delay, see rate-limiting-and-admission-control, admission by delay, none in tree as a module.
