---
id: circuit-breaker-and-bulkhead-isolation
cite: paper:release-it-stability-patterns
evidence: moderate
thresholds: derived
decision: whether a caller stops calling a failing dependency (circuit breaker), confines each dependency to its own capacity share (bulkhead), or relies on timeouts and retries alone
tools: resilience-patterns
related: backpressure-and-overload, retry-layering-and-schedule-across-call-chain, failfast-and-restart-masking, cache-outage-fail-open-and-warmup, tail-latency-and-fanout, queueing-utilisation-and-littles-law, webhook-delivery-to-third-parties, api-gateway-vs-service-mesh
---
## When
Preconditions: The service calls dependencies it does not control, you know each one's normal latency and error rate, which calls can be dropped or answered from a fallback, and how many threads or connections the service owns in total. [own: a breaker needs a failure rate to trip on and a bulkhead needs a total to divide]
Scale: Needed once one slow dependency can hold every worker: with 200 workers, a dependency that stalls for 10 s while receiving 20 requests per second holds 20 x 10 = 200 workers and the whole service stops. [own: 20 x 10 = 200, the same product as the in-flight law]
## Choose
- Set a timeout on every outbound call first, near the dependency's p99 plus a margin, because a breaker and a bulkhead both assume calls end; resilience-patterns ships a propagated deadline (resilience/docs/deadline.md). [own: a call without a bound never reports a failure to count] [tools: resilience-patterns]
- Give each dependency its own concurrency cap sized from its rate x latency x 2, so a stall in one can use at most its share: with 200 workers and 4 dependencies of 50 each, the worst stall leaves 150 free; resilience-patterns ships a per-process bulkhead with an optional bounded queue (resilience/docs/bulkhead.md), and its limit is per process, not fleet-wide. [cite: paper:little-queuing-formula] [tools: resilience-patterns]
- Put a breaker around a dependency whose failure is slow or whose retries add load: open after a failure ratio over a window (for example 50 percent of at least 20 calls in 10 s), answer from a fallback while open, and probe with a single trial call before closing; resilience-patterns ships a breaker that opens on consecutive failures only, with no failure-ratio window, so the ratio rule here is not provided (resilience/docs/breaker.md). [cite: paper:release-it-stability-patterns] [tools: resilience-patterns]
- Make the fallback explicit per call: stale value, default, queued retry or a clear error; a breaker with no fallback only moves the failure. [own: the open state must return something the caller can act on]
- Keep the breaker per instance and per dependency, not global, and export its state as a metric. [own: a shared state couples all callers to one miscount]
## Avoid
- A breaker beside another layer's retries with no stated owner of the attempt count; one layer owns retries, and the breaker should cut calls while open rather than add attempts. [own: see retry-layering for which layer owns each knob]
- Thresholds on counts below about 20 calls per window, where one failure moves the ratio by 5 points. [own: 1 / 20 = 5 percent per call]
- Sharing one thread pool across dependencies and calling it isolation. [cite: paper:release-it-stability-patterns]
## Trade-offs
Breakers add a failure mode of their own, a dependency that has recovered while the breaker stays open, and cost a fallback to design. Bulkheads waste capacity, because shares that are idle cannot be borrowed and separate queues wait longer than one pooled queue at the same utilisation [cite: paper:kleinrock-queueing-systems]. A breaker still helps with a single failing dependency, because it sheds calls the dependency cannot serve; drop it only when the fallback is the same error and a timeout plus a retry budget already bounds the added load. Prefer a bulkhead where one dependency is slow and a breaker where it is failing.

Reversal trigger: Open a breaker above 50% errors over a 10 s window with at least 20 calls, and drop a bulkhead when its idle share stays over 60% for a week. in a seeded simulation of that rule, 24 hours at a 1% or 5% baseline error rate gave no false opens, but a total outage opened it within 30 s in 99% of runs only at 2 calls per second or more (6% at 1 call per second, 0% at 0.5), so below 2 calls per second count consecutive failures or lengthen the window, and at a 20% baseline error rate and 2 calls per second it opened falsely 9 times a day. [cite: bench:breaker-window-outage-detection]

## Failure modes
- A breaker stuck open after recovery: detect with open duration beyond the probe interval and the dependency's own success rate.
- A bulkhead share too small for normal peaks: detect with rejected-by-limit counts at normal load.
- A fallback that serves wrong data silently: detect with the fallback-served counter and a comparison of fallback answers against the source on a sample.
## Alternatives
- Timeouts, a retry budget and admission limits only, see retry-layering-and-schedule-across-call-chain and backpressure-and-overload: wins when there is one dependency and the fallback is an error; the timeout, bounded retries with a retry budget and load shedding parts are in resilience-patterns, the admission limits beyond its in-flight cap are none in tree.
- Fail open on a cache, see cache-outage-fail-open-and-warmup: the narrow case where the fallback is the origin, built with cache-redis.
- Mesh or proxy level outlier ejection, see api-gateway-vs-service-mesh; none in tree as a module.
- Client library breaker or bulkhead, built with resilience-patterns (Go and Python reference code): wins for a per-process, consecutive-failure breaker; a failure-rate window breaker is none in tree.
