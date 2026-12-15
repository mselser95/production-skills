---
id: parallel-scan-work-distribution
cite: paper:morsel-driven-parallelism
evidence: strong
thresholds: derived
decision: how to spread one analytical query over many cores: static partitions per worker or small work units handed out at run time
tools: db-clickhouse
related: analytical-query-execution, columnar-storage-layout, hot-key-and-skew-mitigation
---
## When
Preconditions: One query scans or aggregates a large table on a multi-core machine, and the cost per row differs by partition (filters that match unevenly, skewed join keys, a mix of cached and cold pages). [own: uneven cost per partition is what makes static splitting lose]
Scale: Tables above a few million rows and machines above 8 cores; below that a single worker is competitive and startup cost of parallel workers is not repaid. [own: planning figure, assuming per-query worker startup near a millisecond]
## Choose
- Cut the input into many small units, far more units than workers, and let each idle worker take the next unit; the fast workers then absorb the slow units. [cite: paper:morsel-driven-parallelism]
- Run one worker per core for the whole query and let the plan stay unaware of the degree of parallelism, so the degree can change while the query runs when another query arrives. [cite: paper:morsel-driven-parallelism]
- Prefer units whose memory is local to the core that processes them on a multi-socket machine, with a worker taking a remote unit only when its local ones are done. [cite: paper:morsel-driven-parallelism]
- Cap parallel workers per query, so that one scan does not take every core from the others; set the cap from concurrent query count. [own: the cap is cores divided by expected concurrent queries] [tools: db-postgres]
- Check the plan for a parallel node and the number of workers launched against planned, before tuning anything else. [own: a silent fall back to serial is the common failure] [tools: db-postgres]
```sql
-- Postgres parallel scan settings
SET max_parallel_workers_per_gather = 4;
SET parallel_setup_cost = 500;
EXPLAIN (ANALYZE) SELECT count(*) FROM events WHERE kind = 'x';
```
- Keep two sizes apart: the work unit handed to a worker is chosen for load balance, the vector inside it for cache fit, so a unit holds many vectors and changing one knob does not force the other. [cite: paper:morsel-driven-parallelism] [cite: paper:monetdb-x100]
- To parallelise a plan built from row-at-a-time iterators, insert an exchange operator where data must be repartitioned or gathered and leave every other operator unchanged and unaware of it: the exchange runs its input side in separate processes, routes rows by a partition function, and hands them to consumers through the same next-row interface. Use run-time work-unit hand-out instead when skew leaves a fixed partition function unbalanced. [cite: paper:volcano-exchange-parallelism]
## Avoid
- Hash-partitioning the input into exactly one piece per worker when the key is skewed: the worker that gets the hot key sets the finishing time of the query. [cite: paper:morsel-driven-parallelism]
- Turning parallelism up on an OLTP primary during traffic; analytical scans compete with transactions for the same cores and cache. [own: the primary's latency budget is spent on transactions first]
## Trade-offs
Fine-grained units balance load and cost scheduling overhead per unit and more shared state in the dispatcher; static partitions cost nothing at run time and are only good when the cost per partition is uniform. Reverse to static partitions when profiles show all workers finish within a few percent of each other.

Reversal trigger: Use small run-time work units when static partitions leave the slowest worker over 1.5 times the mean time; static is fine below that. [own: 1.5 times the mean makes the slowest worker the query time]

## Failure modes
- Workers planned but not launched. Detect with workers launched against workers planned in EXPLAIN ANALYZE or the engine's parallel-worker counters.
- One straggler ends the query. Detect with per-worker time spread in the plan.
## Alternatives
- Columnar engine whose scans are already parallel, built with db-clickhouse.
- Read replica for the analytical queries, a PostgreSQL technique (the db-postgres module ships one server and no replication topology).
- Embedded analytics engine: none in tree.
