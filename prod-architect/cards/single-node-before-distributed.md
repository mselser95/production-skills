---
id: single-node-before-distributed
cite: paper:scalability-but-cost
evidence: moderate
thresholds: derived
decision: measure what one well-configured node achieves before adding nodes, and distribute only past a proven single-node ceiling
tools: db-postgres, infra-kubernetes
related: monolith-first-module-boundaries, oltp-vs-analytics-store, deployment-substrate-choice, embedded-vs-server-relational-store, load-parameters-and-scaling-path, managed-vs-self-hosted-data-system
---
## When
Preconditions: A workload feels slow or is forecast to outgrow one machine, and nobody has yet profiled one node with a tuned configuration. Checkable state: CPU, memory bandwidth and IO utilization of the single node at peak, plus the cost per unit of work.
Scale: Decide only when a tuned single node sustains less than 70 percent [own: planning figure tuned per workload] of forecast peak throughput with the working set still above the memory of the largest single node you can buy [own: bigger RAM or faster disks come before distribution].
## Choose
- Establish a single-threaded, well-written baseline first and report the number of cores or machines a distributed system needs before it beats that baseline. [cite: paper:scalability-but-cost]
- Profile where one transaction spends its time: buffer management, locking, logging and latching take a large share of the work, so a leaner engine design can beat adding hardware. [cite: paper:oltp-through-looking-glass]
- Understand the standard components of a database engine, such as process model, storage, transaction manager and query processor, and tune them before replacing them. [cite: paper:architecture-of-a-database-system] [tools: db-postgres]
- Scale up first, then add replicas for reads, and shard only when write throughput or data size exceeds one node after tuning. [own: ordering by increasing operational cost] [tools: db-postgres]
- Run an embedded engine in process for analytical or batch work that fits on one box, before building a cluster for it. [cite: paper:duckdb]
- Distribute only when the tuned node covers less than 70 percent of forecast peak and scale-up plus read replicas are exhausted; measure that baseline with settings like these and a load run. [own: decision rule combining the two exit tests above] [tools: db-postgres]
```ini
shared_buffers = 8GB
effective_cache_size = 24GB
max_connections = 200
```
```sh
pgbench -c 64 -j 8 -T 300 -P 10 appdb
```
## Avoid
- Judging a system by how well it scales with more nodes, since a system that scales perfectly can still be slower than one thread. [cite: paper:scalability-but-cost]
- Adding a cluster to hide a bad query plan or a missing index. [own: a distributed system multiplies an unfixed cost]
## Trade-offs
One node gives simple failure semantics, local transactions and low cost, but a hard capacity ceiling and a larger blast radius per host. Distribution gives headroom and fault isolation and adds coordination: network round trips, partial failure, rebalancing and operations burden. Hot standby on a second node recovers most of the availability without the scale-out complexity.
Reverse when the tuned single node, on the largest affordable instance, misses the forecast peak or the availability target.

Reversal trigger: Distribute when one node exceeds 70% of CPU, memory or disk at peak after tuning, or its restore time exceeds the recovery objective. [own: 70 percent leaves a third for a node failure]

## Failure modes
- Capacity is hit on a Friday because the ceiling was never measured. Detect it by tracking saturation of the busiest resource weekly, with an alert at 70 percent [own: planning figure tuned per workload] of the benchmarked ceiling.
- The cluster is slower than the old node. Detect it by keeping the single-node benchmark in CI and comparing end-to-end throughput per core after each topology change.
- Sharding is introduced and cross-shard queries dominate. Detect it with the share of queries touching more than one shard.
## Alternatives
- Vertical scaling of one primary, built with db-postgres: wins while the tuned node has headroom.
- Read replicas of the same engine, a PostgreSQL technique (the db-postgres module ships one server and no replication topology): win when reads exceed writes by a wide margin and a few seconds of staleness is fine.
- Orchestrated horizontal scale of stateless tiers, built with infra-kubernetes: wins for the compute tier, which carries no durable state.
