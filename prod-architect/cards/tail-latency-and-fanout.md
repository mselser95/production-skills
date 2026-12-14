---
id: tail-latency-and-fanout
cite: paper:tail-scale
evidence: strong
thresholds: derived
decision: budget p99 rather than the mean for fan-out requests, and choose hedging, deadlines and graceful degradation to contain it
tools: service-go, service-node, service-python, service-rust, infra-kubernetes, resilience-patterns
related: end-to-end-and-layering, observability-from-day-one, cache-consistency-at-scale, deployment-substrate-choice, latency-percentiles-and-slo-budgets, load-balancing-strategy, rate-limiting-and-admission-control, sampled-load-choice-and-stale-signal, transport-and-rpc-choice, queryable-freshness-contract, trace-sampling-and-context-propagation, service-runtime-choice, request-reply-over-broker, circuit-breaker-and-bulkhead-isolation
---
## When
Preconditions: A user request fans out to N backends and waits for all or most of them, with a per-backend tail percentile [own: percentile choice follows the latency target] known from metrics and a user-facing latency target in milliseconds.
Scale: With a 1 percent slow rate per backend, the chance that a request sees at least one slow reply grows quickly with width: roughly 63 percent at a width of 100 [cite: paper:tail-scale], so worry from a width above 10 [own: planning figure tuned per workload].
## Choose
- Set the latency budget on a high percentile of the whole fan-out, and compute it from the per-backend tail and the fan-out width. [cite: paper:tail-scale]
- Send a hedged duplicate to a second replica only after the first has run past the backend p95 latency, and cancel the loser; this defers most hedges and costs about 5 percent extra load; resilience-patterns ships hedging for idempotent reads only, never writes (resilience/docs/hedge.md). [cite: paper:tail-scale] [tools: service-go, resilience-patterns]
- Propagate one deadline down the call chain, and drop work whose deadline has passed instead of finishing it; resilience-patterns ships deadline propagation (resilience/docs/deadline.md). [own: abandoned work only adds load during an overload] [tools: service-go, service-rust, resilience-patterns]
- Return a partial answer when some shards time out, stating the lost share, and decide per feature whether completeness or availability matters more. [cite: paper:harvest-yield-scalable-tolerant]
- Trace a slow request across all hops to find which backend made it slow before choosing a mitigation. [cite: paper:dapper-large-scale-distributed] [tools: infra-kubernetes]
- Express the hedge in the client's service config as a fixed delay set from the measured p95 (it is a duration, not a percentile), with a token budget to cap retries. [own: the gRPC service config is one real place to set this] [tools: service-go]
- Schedule collections instead of suffering them: take the node out of the balancer, drain in-flight requests, collect, rejoin, or roll restarts before long-lived heap builds up; p99 then stops carrying the pause. [cite: ddia1:ch08 §Limiting the impact of garbage collection]
```json
{
  "hedgingPolicy": {
    "maxAttempts": 2,
    "hedgingDelay": "0.050s",
    "nonFatalStatusCodes": ["UNAVAILABLE"]
  },
  "retryThrottling": {"maxTokens": 10, "tokenRatio": 0.1}
}
```
- Where backends differ in speed or may stutter, split work by pull from a shared queue or in proportion to observed rate and not in equal fixed shares: an equal split makes the whole request as slow as its slowest share. Keep equal shares only when backends are alike and their speed is steady. [cite: paper:fail-stutter-fault-tolerance]
- Where many requests share one connection over lossy or mobile paths, one lost packet on an ordered byte stream stalls every request behind it and inflates the tail; prefer a transport that recovers loss per stream, and keep the simpler transport on low-loss datacenter paths where that stall is rare. [cite: paper:quic-transport-protocol]
## Avoid
- Retrying every timed-out call at every layer, which multiplies load by a power of the depth and starts a retry storm. [own: retry amplification is multiplicative across layers]
- Alerting only on mean or median latency. [cite: paper:tail-scale]
- Hedging non-idempotent writes. [own: a duplicated write doubles its side effect]
## Trade-offs
Hedging and partial answers spend extra capacity and some result quality for a lower tail. Strict completeness keeps answers exact but makes the slowest backend set your latency. Deadlines protect the system under overload and surface as visible errors earlier, which callers must handle.
Reverse hedging when the backend is saturated or the call is not idempotent, and use deadlines and partial answers alone.

Reversal trigger: Hedge a request only after the p95 latency and cap hedges at about 5% extra load [cite: paper:tail-scale §Hedged requests]; in a seeded 10-server queue simulation with 2% stragglers that held at 30 to 40% utilisation (4 to 5% extra load, p99 down 81%), but a hedge whose losing copy is left to finish tipped into runaway load from 50% utilisation (6 of 8 seeds over 10% extra load, none up to 45%), a delay taken from a quiet system's p95 hedged 13% of requests at 70% utilisation, and even a delay re-measured at the current load with queued losers dropped cut p99 by 73% at 70% utilisation and 33% at 80%, so cancel the losing copy, re-measure the delay under load, and stop hedging at about 80% utilisation [cite: bench:hedge-load-extra-load]; move to degradation or smaller fan-out when fan-out exceeds 100 and p99 of one leg is above the request budget divided by 10. [own: a hundred legs make the slowest leg set the request; per-leg p99 against budget over 10 in a fan-out replay settles the divisor]

## Failure modes
- Hedging amplifies an overload and tips a slow system into a stuck state. Detect it by watching the hedge rate and total request rate; a hedge rate above 5 percent [own: matches the hedge budget above] should disable hedging.
- Partial results silently degrade a downstream decision. Detect it with a counter of answers returned with a missing share, per feature.
- A single slow shard drives the p99. Detect it with per-backend latency histograms and per-shard tracing.
## Alternatives
- Replicated backends with hedging, built on infra-kubernetes services: wins when requests are idempotent and spare capacity exists.
- Caching the slow leaf, built with cache-redis: wins when the slow part is a repeated read of a few hot keys.
- Queue the work and answer later, built with broker-sqs: wins when the user does not need the result in the request.
