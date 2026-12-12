---
id: rate-limiting-and-admission-control
cite: paper:overload-control-wechat-microservices
evidence: moderate
thresholds: derived
decision: where a request is limited or refused, by what signal, and in what priority order when the system is short of capacity
tools: cache-redis, service-go, service-node, resilience-patterns
related: backpressure-and-overload, tail-latency-and-fanout, idempotency-and-retries, hot-key-and-skew-mitigation, latency-percentiles-and-slo-budgets, queue-delay-target-and-drop-policy, operations-friendly-service-design, per-tenant-capacity-and-admission, retry-layering-and-schedule-across-call-chain, webhook-delivery-to-third-parties, api-gateway-vs-service-mesh
---
## When
Preconditions: Several tenants or request classes share one capacity pool, you can measure each hop's queueing time, and requests have a business importance you can name before the work starts (a payment versus a report). [own: priority and the signal need both to be known]
Scale: Planning is useful once one tenant can use more than its fair share of a dependency, or once a call chain is more than two services deep; below that, a single concurrency cap per dependency is enough. [own: planning condition, not a source figure] Numeric bar: a call chain of 3 or more services, or a tenant over 1 fair share. [own: three hops let one slow tenant starve the chain]
## Choose
- Refuse work at the service entry when it cannot be finished in time, and keep a tested switch that sheds optional features during a crisis. [cite: paper:designing-deploying-internet-scale-services]
- Limit in three places for three reasons: at the edge to protect the whole system, per tenant to protect tenants from each other, and per dependency to protect the dependency from its callers. [own: each place guards a different resource]
- Use a token bucket for a contractual rate (a tenant's allowed requests per second, with a burst); use a concurrency limit for a dependency, because in-flight work, not arrival rate, is what exhausts it; resilience-patterns ships the concurrency side as a bulkhead and a server-side in-flight cap (resilience/docs/bulkhead.md, resilience/docs/shed.md), and no token bucket or priority ranking. [own: rate bounds arrivals, concurrency bounds simultaneous work] [tools: resilience-patterns]
- Shed on queue delay, not queue length: refuse when even the shortest wait seen over a recent interval stays above a target, since that means a standing queue; a long queue that drains fast is healthy. [cite: paper:controlling-queue-delay]
- Rank requests by business importance and refuse the least important first; the rank is assigned once, at the entry point, and travels with the request. [cite: paper:overload-control-wechat-microservices]
- Make the decision coordinated along the call chain: a downstream service that is overloaded tells its callers what priority it now accepts, so they refuse early instead of sending work that dies later. [cite: paper:overload-control-wechat-microservices]
- Keep the shared tenant limiter in one atomic server-side script (increment, and set the expiry when the count is 1), and fall back to a local limit if the store is unreachable. [own: a limiter that fails closed becomes the outage] [tools: cache-redis]
- Return an explicit refusal that tells the client to back off (a retry delay), and let clients count refusals against a retry budget. [own: refusals without a delay invite immediate retries]
```sh
a="local c = redis.call('INCR', KEYS[1]) "
b="if c == 1 then redis.call('EXPIRE', KEYS[1], ARGV[1]) end "
redis-cli EVAL "$a$b return c" 1 rl:tenant-42:window 90
```
## Avoid
- Rejecting by queue length only, or an unbounded queue with no age limit, since both hide a standing queue. [cite: paper:controlling-queue-delay]
- Immediate retries of refused requests at every layer; the retry budget and its failure mode are in backpressure-and-overload. [own: pointer to the committed card, not restated]
- A limiter whose failure refuses all traffic. [own: it moves the single point of failure into the limiter]
- Random shedding that treats a critical request like a background one, or refusing at the last hop after upstream work is spent. [cite: paper:overload-control-wechat-microservices]
## Trade-offs
Admission control buys a stable system under overload and fairness between tenants; you pay with refused requests, a priority table that needs an owner, and a shared limiter that adds a call per request. The window counter above is the cheap, approximate form (a burst can straddle two windows); use a token bucket when the burst allowance is part of the contract. Reverse a per-tenant global limit to a local one when the shared store's latency is a visible part of the request budget; reverse queue-delay shedding to a plain concurrency cap when requests have no meaningful wait time. [own: reverse conditions from cost and fit]

Reversal trigger: Move limits from per-instance to shared when a tenant spans over 3 instances and overshoot exceeds 20% [own: with n instances each admitting the full limit locally a tenant can reach n times the cap; admitted rate against configured cap gives the real overshoot]; shed when the average queue wait passes 20 ms against a 500 ms task timeout, as WeChat did [cite: paper:overload-control-wechat-microservices §4.1].

## Failure modes
- Refusal storm: clients retry refused work and keep the system saturated. Detect with the refused-request rate staying high after the trigger traffic ends.
- Priority inversion: important requests wait behind unimportant ones in one queue. Detect with queue wait time per priority class.
- Limiter store down or slow. Detect with limiter call latency and a fallback-to-local counter.
- Thresholds set once and left, so shedding starts too late or too early. Detect with the share of refused requests against the wait time at the point of refusal.
## Alternatives
- Shared limiter state, built with cache-redis: wins when many instances must enforce one tenant budget.
- In-process limiter in the service library, built with service-go: wins when a per-instance limit is enough and no extra hop is wanted.
- Edge or gateway rate limits: none in tree.
