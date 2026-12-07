---
id: queue-delay-target-and-drop-policy
cite: paper:controlling-queue-delay
evidence: strong
thresholds: derived
decision: whether a work queue is bounded by its length or by how long an item waits, and what is dropped when waiting passes the limit
tools:
related: rate-limiting-and-admission-control, backpressure-and-overload, latency-percentiles-and-slo-budgets
---
## When
Preconditions: A queue sits in front of a worker pool, you can stamp each item at enqueue, and you know the wait a caller still tolerates in milliseconds. [own: the stamp makes sojourn time measurable]
Scale: Length caps fail first when service time varies by more than 10 times between requests, since the same length means very different waits. [own: a 100-item queue holds 1 s of work at 10 ms each and 100 s at 1 s each]
## Choose
- Bound the time an item spends queued, not the item count; delay is what the caller experiences and what grows when a queue stands full. [cite: paper:controlling-queue-delay]
- Separate a burst that drains from a standing backlog that does not: act only when the minimum wait over a recent interval stays above the target. [cite: paper:controlling-queue-delay]
- Drop or reject from the head of the queue once it trips, so the oldest and most likely abandoned work goes first. [own: head items have waited longest and often belong to callers that already timed out]
- Take the target from the caller deadline minus service time, and the interval from the burst length you want to ride out. [own: the paper's internet defaults do not fit service queues] [cite: paper:controlling-queue-delay]
- Report queueing delay apart from service time, since the response time a client sees includes the wait. [cite: ddia2:ch02]
- Treat shedding as the way out of a metastable state: a sustaining loop such as retries or cold caches keeps load high after the trigger ends, so keep dropping until the loop breaks, not until the trigger passes. [cite: paper:metastable-failures-distributed-systems]
- Use queue wait as the overload signal and decide admission by a request priority fixed at the entry point, so work that already consumed upstream effort is not dropped late downstream. [cite: paper:overload-control-wechat-microservices]
## Avoid
- A large buffer to avoid errors: it hides overload and turns it into latency. [cite: paper:controlling-queue-delay]
- Tuning the length cap by testing at one request size. [own: the safe length depends on the service-time mix, which changes]
## Trade-offs
A delay target sheds earlier than a length cap under slow requests and may reject work a longer queue would have served; callers need a retry policy that tolerates it.
## Failure modes
- Standing queue with every caller timing out. Detect it with minimum queue wait per interval above target.
- Rejection storms from retries. Detect it with the retry share of arrivals and the rejection rate.
## Alternatives
- Priority shedding in rate-limiting-and-admission-control on cache-redis counters.
- Concurrency caps in service-go worker pools.
- Active queue management in the network layer; none in tree.
