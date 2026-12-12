---
id: query-planner-trust-and-limits
cite: paper:good-query-optimizers-really
evidence: strong
thresholds: derived
decision: when to trust the cost-based planner, when to feed it better statistics, and when to restructure the query
tools: db-postgres
related: index-and-access-path-choice, analytical-query-execution, declarative-queries-and-optimizer-search, optimizer-search-and-extensibility
---
## When
Preconditions: A query plan differs from what you expect, or the estimated and actual row counts in EXPLAIN ANALYZE diverge at some node; you can run ANALYZE and edit the SQL. [own: the decision starts from a measured estimate gap]
Scale: Treat a node as suspect when actual rows differ from estimated rows by a factor above 10; the error compounds with each join above it. [own: planning heuristic, one order of magnitude changes join choices]
## Choose
- Trust the planner by default: it picks plans from statistics and a cost model, so most queries get a sound plan without hints. [cite: paper:overview-query-optimization-relational] [tools: db-postgres]
- Look first at cardinality estimates: errors in them, more than the cost model or the join order search, are what make plans bad. [cite: paper:good-query-optimizers-really] [tools: db-postgres]
- Fix estimates at the source: run ANALYZE after bulk loads, raise the statistics target on skewed columns, and declare extended statistics for columns that are correlated. [own: the planner assumes independence unless told otherwise] [tools: db-postgres]
- Keep joins few and small: filter early and join on indexed keys; when estimates degrade with depth, split a wide join into steps with an AS MATERIALIZED CTE (since Postgres 12 a plain CTE is inlined) or a temporary table plus ANALYZE. [own: filtering early limits estimate error; CTE inlining is documented Postgres behaviour] [tools: db-postgres]
- When one query stays wrong after statistics, restructure it (denormalize a column, pre-aggregate, rewrite a correlated subquery) rather than pin a plan. [own: a rewrite survives data change; a hint bakes in today's shape]
- Expect a wide join to leave the exhaustive search: Postgres bounds it with join_collapse_limit and geqo_threshold, after which plans are heuristic. [own: Postgres settings; the paper only motivates bounded search] [cite: paper:overview-query-optimization-relational] [tools: db-postgres]
```sql
CREATE STATISTICS orders_region_city (dependencies, ndistinct, mcv)
  ON region, city FROM orders;
ALTER TABLE orders ALTER COLUMN status SET STATISTICS 500;
ANALYZE orders;
```
## Avoid
- Forcing plans with session settings (enable_nestloop off) in application code; they hide the real problem and rot. [own: global switches affect every query in the session]
- Reading the cost number as time; use actual time and buffers. [own: cost is a unitless estimate]
- Testing with a tiny dataset; plans change with volume and distribution. [cite: paper:good-query-optimizers-really]
- Treating a plan found once as permanent; statistics drift. [own: autovacuum analyze runs by threshold, not by calendar]
## Trade-offs
Better statistics cost ANALYZE time and catalog size and may still miss exotic skew. Restructuring costs code complexity and makes the query less readable but stable.
Reverse when extended statistics do not move the estimate; then restructure the query instead. [own: fallback ordering of remedies]

Reversal trigger: Rewrite a query when its estimated and actual rows differ by over 10 times after fresh statistics; rely on hints only after that. [own: ten times estimate error exceeds what statistics noise explains]

## Failure modes
- Plan flip after a data load. Detect with p95 per query id from pg_stat_statements, with plans captured by auto_explain (log_min_duration).
- Nested loop over a badly underestimated join. Detect with actual rows above estimated rows in EXPLAIN ANALYZE.
- Stale statistics on a large table. Detect with last_autoanalyze age in pg_stat_user_tables.
## Alternatives
- Plan hints through an extension: none in tree; wins only as an emergency measure.
- Precomputed summary table, built with db-postgres: wins when a query is always the same heavy aggregate.
- Separate analytical engine: none in tree; wins when join-heavy reporting threatens the primary.
