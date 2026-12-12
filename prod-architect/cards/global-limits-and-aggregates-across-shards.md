---
id: global-limits-and-aggregates-across-shards
cite: paper:life-beyond-distributed-transactions
evidence: moderate
thresholds: derived
decision: how to enforce a quota, count limit or sum rule ("at most N", "total under X") when the rows are spread over shards
tools: db-postgres, broker-kafka
related: uniqueness-across-partitions-via-log, sharded-secondary-indexes-and-routing, cross-service-transactions, application-validations-vs-database-constraints, shard-key-choice-by-access-pattern, idempotency-and-retries
---
## When
Preconditions: The data is sharded, a rule bounds an aggregate across shards (tenant quota, global stock, spend ceiling), and you know the limit, the request rate against it, and how much overshoot the business tolerates. [own: tolerated overshoot decides which design is acceptable]
Scale: A limit of 10000 units over 20 shards gives each shard 10000 / 20 = 500 units; if the shards use them unevenly, some run dry while others hold spare. [own: 10000 / 20 = 500 units per shard]
## Choose
- If the rule is per entity, make the entity the shard key so one shard enforces the rule inside a local transaction. [cite: paper:life-beyond-distributed-transactions] [tools: db-postgres]
- For a hard limit, give each shard an escrow share of the budget, spend locally without coordination, and ask a coordinator for more only when the share runs low; when the share is exhausted and the coordinator is unreachable, deny (fail closed) and never spend past the local share. [own: shares sum to the limit, so no overshoot] [tools: db-postgres]
- Rebalance shares in the background by returning unused budget to the coordinator when a share sits idle, and size each refill so the coordinator is called at most about once per few seconds per shard. [own: refill size trades coordinator load against stranded budget]
- For a soft limit, let shards count locally and reconcile into a global total periodically; accept overshoot of up to the request rate times (reconcile interval plus propagation lag). [own: at 200 requests per second, each costing one unit, and a 5 s interval, 1000 units plus 200 per second of lag]
- Make every spend and refill idempotent with a request id, so a retried message does not consume budget twice. [cite: paper:life-beyond-distributed-transactions] [tools: broker-kafka]
- Where the rule is legal or monetary, route it through one coordinator row per limit and accept its throughput cap. [own: a single row gives exact answers at the cost of a hot key]
## Avoid
- Summing counts from every shard at request time to decide admission. [own: the sum is stale before the decision is made and costs a fan-out]
- Giving every shard the full limit. [own: the total can reach the limit times the shard count]
- Coordinating a limit whose breach is cheap to repair: where an oversell, overbooking or overdraft can be fixed with an apology, refund or fee at a known cost, accept the write, check afterwards, and cap exposure (a per-day limit); coordinate only where the repair cost exceeds the coordination cost. [cite: ddia1:ch12]
## Trade-offs
Escrow keeps requests local and strands budget on idle shards. A coordinator row is exact and caps throughput. Periodic reconcile is cheapest and overshoots. Reverse from reconcile to escrow when measured overshoot exceeds the tolerance, and from escrow to a single coordinator row when stranded budget causes denials while total usage is below 80 percent of the limit. [own: the 80 percent trigger is a planning figure]

Reversal trigger: Move from per-shard quotas to a central counter when one tenant's traffic is spread over 4 or more shards and shard-local limits allow over 20% overshoot. [own: a fifth overshoot of a quota is where billing disputes begin]

## Failure modes
- Limit exceeded. Detect with global usage summed over shards against the limit on a schedule.
- Valid requests denied while budget is stranded. Detect with denials per shard against the unused share.
- Coordinator down blocks refills. Detect with refill error rate and the count of shards under 10 percent of their share.
## Alternatives
- Single central counter on db-postgres, exact and simplest while load stays small.
- Event-sourced usage ledger replayed from broker-kafka to compute totals asynchronously.
- Consensus-backed counter via a coordination service, none in tree.
