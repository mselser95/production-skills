---
id: per-tenant-capacity-and-admission
cite: paper:dynamodb-predictable-performance
evidence: moderate
thresholds: derived
decision: how a shared, partitioned data service gives each tenant or table predictable latency: static per-partition quotas, bursting, table-wide admission control, or splitting partitions by observed load
tools: cache-redis, db-postgres
related: multi-tenancy-data-isolation, rate-limiting-and-admission-control, hot-key-and-skew-mitigation, metrics-cardinality-budget
---
## When
Preconditions: Many tenants or tables share storage nodes, each has a provisioned or contracted throughput, and access within a tenant is uneven across its partitions. [own: uneven access is what breaks per-partition quotas]
Scale: Revisit quotas when any tenant's busiest partition takes more than 2x its even share of the tenant's quota, or when throttles hit tenants who are under their total limit. [own: throttling below total limit is the symptom]
## Choose
- Value predictable latency over peak efficiency: a tenant should see the same response time at its expected load, every day. [cite: paper:dynamodb-predictable-performance]
- Do not split a tenant's quota evenly across its partitions and enforce it there alone; uneven access then throttles a tenant that is well under its total limit. [cite: paper:dynamodb-predictable-performance]
- Let a partition borrow unused capacity for short bursts, as long as the node it sits on has headroom. [cite: paper:dynamodb-predictable-performance]
- Enforce the tenant's limit with table-wide admission control backed by token buckets, so hot partitions draw on the tenant's total rather than a fixed slice. [cite: paper:dynamodb-predictable-performance] [tools: cache-redis]
- Split a partition by observed consumption, not only by size, and move busy partitions off overloaded nodes. [cite: paper:dynamodb-predictable-performance]
- On one relational database shared by tenants, approximate this with a per-tenant concurrency limit at the connection pool and a statement timeout per tenant role. [own: pool slots are the scarce resource there] [tools: db-postgres]
## Avoid
- A single global limiter that cannot tell one heavy tenant from many light ones. [own: one tenant then sets everyone's latency]
- Splitting by load when the load is a single hot key; splitting cannot divide one key. [own: one key always lands on one side of a split]
- Admission state in the request path that adds a remote call per request; cache tokens locally and refill in batches. [own: a per-request remote check doubles tail latency]
## Trade-offs
Table-wide admission and load-based splitting keep tenants under their limits unthrottled, at the cost of a distributed admission service and more partition moves. Static per-partition quotas are simple and isolate nodes well but throttle skewed tenants. Reverse toward static quotas when tenants are uniform and few; reverse toward load-aware admission when throttle tickets come from tenants under their contracted rate.

Reversal trigger: Move a tenant to its own partition when it uses over 25% of a partition's throughput for an hour; raise quotas only when throttling exceeds 1% of its requests. [own: a quarter of a partition for an hour crowds the neighbours]

## Failure modes
- Throttling of a tenant below its total limit. Detect with throttled requests per tenant split by tenant utilisation band.
- Burst capacity exhausted node-wide, so bursting tenants hurt neighbours. Detect with node utilisation above 80 % while bursts are granted.
- Hot key that no split can fix. Detect with requests per key, top 10 per partition, against partition limit.
## Alternatives
- Token buckets per tenant in a shared cache, built with cache-redis: wins for an application-level limiter across many instances.
- Per-tenant connection limits and timeouts, built with db-postgres: wins for a single shared database.
- Managed partitioned store with built-in adaptive capacity: none in tree.
