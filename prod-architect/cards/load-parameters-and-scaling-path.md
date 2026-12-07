---
id: load-parameters-and-scaling-path
cite: ddia2:ch02
edition: 2e
evidence: moderate
thresholds: derived
decision: which load parameter limits the system next and which scaling step (tune, vertical, read replicas, partitioning) to take
tools: db-postgres, cache-redis, infra-kubernetes
related: single-node-before-distributed, partitioning-and-rebalancing, cache-sizing-and-admission
---
## When
Preconditions: You have measured, not guessed, the dominant load parameter (requests per second, fan-out per request, read to write ratio, working set size) and the resource that saturates first. [own: measurement precondition, a judgement call of this card]
Scale: Act when the saturating resource passes 60% sustained at the daily peak, or the projected growth reaches it within one quarter. [own: headroom planning figure, a judgement call of this card]
## Choose
- Name the load parameter first; scaling the wrong axis (more app pods for a database bound workload) changes nothing. [own: axis-first rule, a judgement call of this card]
- Step 1 tune: query plans, indexes, connection pools, caching of hot reads. Typically buys 2 to 10 times before hardware changes. [own: planning range, workload dependent, a judgement call of this card] [tools: db-postgres]
- Step 2 vertical: a larger node is cheaper than a distributed design until one node tops out, roughly 100 to 200 cores or a few TB of RAM. [own: planning bound for commodity cloud shapes]
- Step 3 read scale: replicas or a cache when reads exceed 10 times writes. [own: ratio figure, a judgement call of this card] [tools: cache-redis]
- Step 4 partition only when a single writer or its disk is the bottleneck; keep the key choice reversible. [own: ordering heuristic, a judgement call of this card] [tools: db-postgres]
- Stateless tiers scale out by replica count behind a balancer; autoscale on queue depth or saturation, not CPU alone. [own: signal choice, a judgement call of this card] [tools: infra-kubernetes]
## Avoid
- Designing for a load ten years out; plan for 10 times the current peak and re-plan. [own: horizon rule, a judgement call of this card]
- Averaging the load: use the p99 hour, not the daily mean. [own: peak sizing, a judgement call of this card]
## Trade-offs
Each step adds a failure mode and operational cost; scale out earlier than needed and you pay that cost for nothing, later than needed and you migrate under pressure. Reverse a step when the measured gain is below 1.5 times the cost increase.
## Failure modes
- Scaling wrong tier. Detect by checking which resource is saturated (CPU, IO, locks, connections) before the change and after.
- Fan-out amplification: one request triggers N calls. Detect with downstream requests per upstream request.
- Autoscaler oscillation. Detect with replica count changes more than 4 per hour.
## Alternatives
- Single larger node, built with db-postgres.
- Cluster autoscaling, built with infra-kubernetes.
- Sharded distributed store, see partitioning-and-rebalancing; none in tree as a module.
