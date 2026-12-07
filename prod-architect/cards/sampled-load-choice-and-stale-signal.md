---
id: sampled-load-choice-and-stale-signal
cite: paper:power-two-choices-randomized-load
evidence: strong
thresholds: derived
decision: how many backends to sample when picking one for a request or a task, and how fresh the load figure must be
tools: infra-kubernetes
related: load-balancing-strategy, tail-latency-and-fanout, hot-key-and-skew-mitigation
---
## When
Preconditions: Many independent dispatchers (proxies, workers, schedulers) place work onto a pool of interchangeable servers, and each dispatcher can query the load of a few servers, not all. [own: a single dispatcher with exact global state can use least-loaded directly]
Scale: Pools of more than about 10 servers; below that, scanning all servers costs nothing. [own: planning figure, assuming a scan of 10 counters is cheap]
## Choose
- Sample two servers uniformly at random and send the work to the less loaded: the maximum load falls from a logarithmic order to a doubly logarithmic one in the balls-and-bins model, against one random choice. [cite: paper:power-two-choices-randomized-load]
- Stop at two samples for stateless work; a third sample improves the maximum by only a constant factor, while every sample is one more load query. [cite: paper:power-two-choices-randomized-load]
- Measure load as in-flight requests that this dispatcher itself counts, since there is no remote figure to go stale. [own: the local count has zero age]
- If load must come from remote servers, refresh it at an interval short against the service time, and sample fresh; with stale numbers many dispatchers pick the same server together. [own: a herd forms when all dispatchers act on one old reading]
- Use the same pattern for placing shards or tasks on workers: compare two candidates by queue length or free capacity and place on the better. [own: the balls-and-bins argument is not limited to requests] [tools: infra-kubernetes]
## Avoid
- Global least-loaded across many dispatchers on cached figures: the best server gets a burst until the next refresh. [own: all dispatchers see the same lowest value]
- Sampling two with replacement from a very small pool, where the pair is often the same server. [own: with n servers the same-server chance is 1/n per request]
## Trade-offs
Two samples give near-ideal spread with no shared state and no coordination; strict round robin is cheaper and breaks when request cost varies; a global least-loaded view is exact only when it is single and current. Reverse to least-loaded when one dispatcher sees all traffic and the pool is small.
## Failure modes
- Persistent imbalance between servers despite sampling. Detect with the max over median of per-server in-flight count.
- Herd on a recovering server. Detect with a spike of in-flight on the server right after it turns ready.
## Alternatives
- Cluster-level service routing with a proxy tier, built with infra-kubernetes.
- Consistent hashing when locality matters, covered in load-balancing-strategy; none in tree.
