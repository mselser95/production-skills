---
id: retry-layering-and-schedule-across-call-chain
cite: paper:metastable-failures-distributed-systems
evidence: moderate
thresholds: derived
decision: which single layer of a multi-hop call chain owns retries, and the attempt count, delay schedule and budget that layer uses
tools: broker-nats, resilience-patterns
related: backpressure-and-overload, idempotency-and-retries, rate-limiting-and-admission-control, poison-message-and-dead-letter-policy, circuit-breaker-and-bulkhead-isolation, webhook-delivery-to-third-parties, dead-letter-and-poison-message-policy
---
## When
Preconditions: A request crosses at least 3 hops (edge, service, dependency, store), each hop has its own client library, and every hop can fail in a transient way; the end caller has a total deadline you can state in milliseconds. [own: retries pay off only against transient faults]
Scale: Attempts multiply down a chain, so 3 layers that each allow 3 tries send up to 27 calls to the last hop for one user request; decide this above 2 hops or 500 requests per second. [own: 3 x 3 x 3 = 27 worst case]
## Choose
- Retry at exactly one layer, the one closest to the end caller that holds the deadline and an idempotency key; every deeper layer fails fast and reports the error upward. [own: one retrying layer keeps the worst case at its attempt count instead of the product]
- Allow at most 3 attempts in total per request, with the delay doubling from a base of 100 ms and full jitter (a random wait between zero and the current ceiling); resilience-patterns ships this schedule and refuses non-idempotent requests (resilience/docs/retry.md). [own: waits of at most 0.1 + 0.2 = 0.3 s inside an assumed 5 s deadline] [tools: resilience-patterns]
- Extending the budget rule of backpressure-and-overload to a chain, add a client retry budget: retries may use at most about 10% of the recent request rate, so a failing dependency sees 1.1x its normal load rather than 3x; the budget in resilience-patterns is per process, so a fleet-wide cap needs a shared signal that is none in tree (resilience/docs/retry.md). [own: 3 attempts without a budget triple the load exactly when the dependency is weakest] [tools: resilience-patterns]
- Stop retrying when the remaining deadline is shorter than the dependency's p50, and propagate the remaining deadline in a header so the callee can drop work nobody waits for; resilience-patterns ships the shrinking deadline and its header round trip (resilience/docs/deadline.md). [own: a retry that cannot finish is pure extra load] [tools: resilience-patterns]
- For queue consumers, move the schedule onto the broker: a redelivery backoff list with a finite delivery cap replaces in-process sleeping. [own: a sleeping handler holds its lease and a worker slot] [tools: broker-nats]
- Treat retry-driven load as a first-class sustaining effect when reviewing an outage: a trigger that ends can leave the system degraded because retries keep it saturated. [cite: paper:metastable-failures-distributed-systems]
## Avoid
- Library-default retries left on at every hop, each unaware of the others. [own: nobody owns the product of the attempt counts]
- Retrying non-idempotent calls on a timeout without a key; the first attempt may have landed. [own: a timeout is an unknown outcome, not a failure]
- Synchronized backoff with no jitter, which turns a brief blip into periodic spikes at the same instants. [own: identical delays make all clients return together]
## Trade-offs
One retrying layer is easy to reason about and concentrates the policy, but deep layers lose the chance to recover quickly from a local blip. A budget caps the extra load and also caps recovery of a genuinely flaky dependency, so a failing call surfaces to the user earlier.

Reversal trigger: Allow retries at one layer only, with at most 3 attempts and a budget of 10% extra load; add a second layer never without a measured loss above that [own: a tenth extra load is the common retry budget]; in a seeded 10-server queue simulation of a partial outage the budget held the dependency to at most 1.10x its normal load against 2.6x to 2.9x for 3 attempts with no budget (backoff and jitter left that ratio unchanged), but the load ratio is not recovery: with the outage load above capacity, 3 attempts without a budget never recovered within 25 s of the outage ending (0 of 3 cells), the budget alone recovered 2 of 3 (one cell still saturated by abandoned work), and the budget plus dropping abandoned still-queued requests at the callee recovered 3 of 3, so pair the budget with dropping work nobody waits for and judge a change by time to recover, not by the load ratio [cite: bench:retry-storm-recovery].

## Failure modes
- Retry storm during a partial outage. Detect with the ratio of attempts to first tries per hop and with dependency request rate versus user request rate.
- Budget exhausted while the dependency is healthy because of one bad deploy. Detect with the count of requests refused by the budget, alerted per client.
- Duplicate side effects from a retried write. Detect with the rate of idempotency-key hits on the receiving side.
## Alternatives
- Broker redelivery with a backoff list and a delivery cap, shipped as the orders-worker consumer in broker-nats.
- Retries owned by the platform (a mesh or gateway) for read-only calls; none in tree.
- Fail fast with no retry and let the caller degrade, see backpressure-and-overload; none in tree.
