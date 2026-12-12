---
id: load-parameters-and-scaling-path
cite: ddia2:ch02
edition: 2e
evidence: moderate
thresholds: derived
decision: which load parameter limits the system next and which scaling step (tune, vertical, read replicas, partitioning) to take
tools: db-postgres, cache-redis, infra-kubernetes
related: single-node-before-distributed, partitioning-and-rebalancing, cache-sizing-and-admission, autoscaling-and-resource-limits, queueing-utilisation-and-littles-law
---
## When
Preconditions: You have measured the dominant load parameter (requests per second, fan-out per request, read to write ratio, working-set size) and the resource that saturates first. [own: scaling the wrong axis changes nothing, so measurement comes first]
Scale: Act when the saturating resource at the daily peak reaches the level where your p99 starts to climb (find it in a load test) or when growth projects to it within one planning period; for growth g per month and current utilisation u, months left = ln(limit/u) / ln(1+g). [own: compound-growth arithmetic, inputs are yours]
## Choose
- Size per-instance CPU and memory from observed usage history with an automated recommender, sized more cautiously for memory than CPU, instead of launch-time guesses. [cite: paper:autopilot]
- Name the load parameter first; adding application pods to a database-bound workload changes nothing. [own: the bottleneck decides which tier to scale]
- Step 1, tune: query plans, indexes, pool sizes, caching of hot reads; it is the cheapest step and has no new failure mode, so exhaust it first and record the gain. [own: ordering by cost and by new failure modes] [tools: db-postgres]
- Step 2, vertical: a larger node avoids all distribution cost until one node's cores, memory or disk throughput bound you; check the largest instance shape your provider sells against the projected need. [own: upper bound is a provider fact you look up] [tools: db-postgres]
- Step 3, read scale: replicas or a cache help only when reads dominate writes; a replica removes at most the read share of load from the primary, so with read share r the primary keeps 1 - r. [own: arithmetic, ignores replication apply cost] [tools: cache-redis]
- Step 4, partition only when a single writer or its disk is the bottleneck, and keep the key choice reversible. [own: partitioning is the hardest step to undo] [tools: db-postgres]
- Scale stateless tiers by replica count behind a balancer, on a saturation or queue-depth signal rather than CPU alone. [own: CPU can be idle while a pool or lock saturates] [tools: infra-kubernetes]
## Avoid
- Designing for a load far past your forecast; plan one step ahead and re-plan, since requirements and the forecast both move. [own: a distant horizon pays distribution costs now for demand that may not come]
- Sizing on the daily mean; size on the peak hour. [own: saturation happens at the peak]
## Trade-offs
Each step adds a failure mode and an operational cost; going early pays it for nothing, going late forces a migration under pressure. Compare the measured gain of a step with its added cost and skip steps whose gain is small.

Reversal trigger: Step from vertical scaling to read replicas when the primary exceeds 60% CPU at peak and reads exceed 80% of load; partition when writes alone pass 60%. [own: 60 percent leaves room for a failover doubling load]

## Failure modes
- Scaling the wrong tier. Detect by recording which resource (CPU, IO, locks, connections) saturates before and after the change.
- Fan-out amplification: one request triggers N calls. Detect with downstream requests per upstream request.
- Autoscaler oscillation. Detect with replica-count changes per hour against the scaling cooldown.
## Alternatives
- Single larger node, built with db-postgres.
- Replica count in the workload manifests, built with infra-kubernetes (the module sets no autoscaler).
- Sharded distributed store, see partitioning-and-rebalancing; none in tree as a module.
