---
id: backpressure-and-overload
cite: paper:metastable-failures-distributed-systems
evidence: moderate
thresholds: derived
decision: how a service bounds queues, sheds load and retries so an overload does not become a sustained outage
tools: broker-rabbitmq, broker-sqs, cache-redis, resilience-patterns
related: cache-aside-and-invalidation, log-vs-queue-messaging, cache-sizing-and-admission, deployment-substrate-choice, latency-percentiles-and-slo-budgets, load-balancing-strategy, queue-delay-target-and-drop-policy, rate-limiting-and-admission-control, reliability-and-fault-tolerance-budgeting, staged-event-driven-concurrency, actor-isolation-and-supervision, stale-while-revalidate-and-origin-shield, retry-layering-and-schedule-across-call-chain, consumer-fetch-batching-and-inflight-cap, stampede-protection-choice, cache-outage-fail-open-and-warmup, queueing-utilisation-and-littles-law, circuit-breaker-and-bulkhead-isolation, api-gateway-vs-service-mesh
---
## When
Preconditions: You know each dependency's capacity, the request deadline in ms, and which requests can be dropped or degraded. [own: shedding needs a priority order]
Scale: Apply to any path where peak demand can exceed capacity, or retries multiply load by more than 2x. [own: planning heuristic, tune per workload]
## Choose
- Give each slow phase or dependency its own bounded queue with admission control at its entry, so that phase rejects early instead of tying up every worker. [cite: paper:seda]
- Bound every in-process queue by size and age, and reject when full; for a managed queue, which is effectively unbounded, alarm on the age of the oldest message. [own: unbounded queues turn overload into latency] [tools: broker-sqs]
- Drop requests whose deadline has already expired instead of working on them; resilience-patterns ships an in-flight cap and a deadline check at the door, in arrival order with no priority classes (resilience/docs/shed.md). [own: the caller has given up] [tools: resilience-patterns]
- Shed load early at the edge and keep serving a degraded answer, trading completeness for availability. [cite: paper:harvest-yield-scalable-tolerant]
- Cap retries with a budget as a fraction of traffic, use backoff with jitter, and pass deadlines downstream; resilience-patterns ships backoff with full jitter and a per-process retry budget, not a fleet-wide one (resilience/docs/retry.md). [own: budget and jitter are standard practice, not stated by the cited papers] [tools: resilience-patterns]
- Shed load, and split resources in a fixed way so the critical path keeps its share. [cite: paper:hints-computer-system-design]
- Fail fast and keep the stable state simple. [own: not stated by the hints paper]
- Give the broker a memory and disk watermark below its container limit, bound each queue by length and bytes with reject-on-full so publishers see a refusal, and alert on the alarm; a broker alarm blocks every publisher, so it is a throttle to monitor and not a capacity plan. [own: a bounded queue and a visible alarm turn overload into a signal] [tools: broker-rabbitmq]
```yaml
client:
  retry_budget_ratio: 0.1
  backoff: exponential-jitter
  timeout_ms: 500
server:
  # at most 0.8 x workers x timeout / service time
  # 10 workers at 10 ms: 400 items; one worker: 40
  queue_max: 200
  shed_when: queue_age_ms_above_200
```
- In a pipeline whose stages slow down independently and whose records cannot be dropped, throttle the sources when a stage's input buffer crosses a high watermark and release them only after it falls below a lower one, so the signal does not flap; reverse to dropping the oldest records where freshness matters more than completeness. [cite: paper:twitter-heron]
## Avoid
- Unlimited retries at every layer, which multiply load and sustain an outage after the trigger ends. [cite: paper:metastable-failures-distributed-systems]
- A cold cache restart sending full traffic to the database. [cite: paper:metastable-failures-distributed-systems] [tools: cache-redis]
- Hedging every request, which adds load when the system is already saturated. [cite: paper:tail-scale]
- One loss policy for every stream: choose per stream between dropping, bounded buffering and blocking the producer; dropping suits sampled gauges that a later value supersedes and corrupts counted events, whose totals silently fall short. [cite: ddia1:ch11]
- Using a replay timeout as the only throttle in a record-at-a-time pipeline: a slow stage makes records time out, the timeouts replay them from the source, and the replays add load to the stage that was already slow; bound the unfinished source records so the source slows first. [cite: paper:storm-at-twitter]
## Trade-offs
Raise the shed threshold when capacity grows; never remove shedding. [own: shedding is a permanent safety valve]
Shedding drops some requests deliberately to keep the rest fast. Budgets lower retry success on brief blips.

Reversal trigger: Raise the shed threshold only after capacity grows; start shedding when the average queue wait passes 20 ms against a 500 ms task timeout, the setting WeChat ran in production [cite: paper:overload-control-wechat-microservices §4.1], or when p99 passes the deadline for 1 minute, and never remove shedding. [own: assumed one minute filters transient bursts from a real breach; replaying incident traces gives the shortest breach that preceded an outage] Size a queue bound in time, not in items: a full queue of Q items waits about Q x service time / workers, so keep Q at or under 0.8 x workers x timeout / service time, because a seeded M/M/c simulation at 1.5 times capacity kept 95 percent of the best goodput only up to a full-queue wait of 0.8 of the client timeout (0.7 for one worker, 0.9 for 50), fell to 37 percent of capacity at 1.0 and to zero from 1.5 when the server serves expired requests, and a bound sized for the healthy service time collapsed when the service time rose 3 times (goodput 0.1 percent of the healthy capacity against an age rule that kept 33, the ceiling of 1 over 3) [cite: bench:queue-bound-goodput-knee]; so pair the bound with the age drop (a request older than the timeout is dropped at the head, never served), which held goodput at every service time tried. Do not read "average wait passes 20 ms against 500 ms" as a fixed utilisation: the mean wait reached 4 percent of the timeout at 68 percent utilisation for one worker and 96 for ten, and dropping each request older than 4 percent of the timeout would have dropped 22 percent of requests at one worker and 90 percent utilisation (1 percent at ten), so use the 20 ms mean wait as a signal to alarm on and the age at a large share of the timeout (0.4 held goodput) as the drop rule.

## Failure modes
- Retry storm: goodput stays low after the trigger clears. Detect with retry ratio and goodput versus offered load.
- Queue age grows. Detect with oldest item age alert.
- Health checks pass while requests fail. Detect with success ratio per route.
## Alternatives
- Managed queue buffering, built with broker-sqs: wins for async work that can wait.
- Shared token-bucket rate limiter, built with cache-redis: wins to cap request rate across many instances.
- Service mesh limits: none in tree.
- Broker flow control, built with broker-rabbitmq: wins when publishers must be slowed by the broker itself, with a bounded queue and alarms alerted on.
