---
id: sampled-load-choice-and-stale-signal
cite: paper:power-two-choices-randomized-load
evidence: strong
thresholds: derived
decision: how many backends to sample when picking one for a request or a task, and how fresh the load figure must be
tools: none
alternatives: none
related: load-balancing-strategy, tail-latency-and-fanout, hot-key-and-skew-mitigation, two-level-vs-distributed-scheduling
---
## When
Preconditions: Many independent dispatchers (proxies, workers, schedulers) place work onto a pool of interchangeable servers, and each dispatcher can query the load of a few servers, not all. [own: a single dispatcher with exact global state can use least-loaded directly]
Scale: Pools of more than about 10 servers; below that, scanning all servers costs nothing. [own: planning figure, assuming a scan of 10 counters is cheap]
## Choose
- Sample two servers uniformly at random and send the work to the less loaded: in the balls-and-bins model one random choice gives a maximum load of order log n / log log n, while two choices give about log log n / log 2 + O(1) (the static result is Azar et al., restated in the cited survey). [cite: paper:power-two-choices-randomized-load]
- Stop at two samples for stateless work; a third sample improves the maximum by only a constant factor, while every sample is one more load query. [cite: paper:power-two-choices-randomized-load]
- Measure load as in-flight requests that this dispatcher itself counts, since there is no remote figure to go stale. [own: the local count has zero age]
- If load must come from remote servers, refresh it at an interval short against the service time, and sample fresh; with stale numbers many dispatchers pick the same server together. [own: a herd forms when all dispatchers act on one old reading]
- Use the same pattern for placing shards or tasks on workers: compare two candidates by queue length or free capacity and place on the better. [own: the balls-and-bins argument is not limited to requests]
- Where task lengths vary widely, queue length at probe time is a poor guess of wait, and several dispatchers sampling in parallel can race onto the same worker; place a reservation at each probed worker and bind the task only when a reservation reaches the front of its queue. [cite: paper:sparrow]
## Avoid
- Global least-loaded across many dispatchers on cached figures: the best server gets a burst until the next refresh. [own: all dispatchers see the same lowest value]
- Sampling two with replacement from a very small pool, where the pair is often the same server. [own: with n servers the same-server chance is 1/n per request]
## Trade-offs
Two samples give near-ideal spread with no shared state and no coordination; strict round robin is cheaper and breaks when request cost varies; a global least-loaded view is exact only when it is single and current. Reverse to least-loaded when one dispatcher sees all traffic and the pool is small.

Reversal trigger: Sample 2 backends rather than more unless load signal age exceeds 1 s; use fresh central load when the cluster is under 10 backends. [own: two choices capture most of the balance gain by the known result]

## Failure modes
- Persistent imbalance between servers despite sampling. Detect with the max over median of per-server in-flight count.
- Herd on a recovering server. Detect with a spike of in-flight on the server right after it turns ready.
## Alternatives
No module in the tree balances request load; the choice is an algorithm inside a proxy or client, so the options are methods: least-loaded on exact state, consistent hashing when locality matters (see load-balancing-strategy), or random pairs as here.
