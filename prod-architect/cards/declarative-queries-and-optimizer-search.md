---
id: declarative-queries-and-optimizer-search
cite: paper:cascades
evidence: strong
thresholds: derived
decision: whether access paths come from a cost-based optimizer behind a declarative query language or from hand-written code and pinned plans
tools: db-postgres
related: query-planner-trust-and-limits, data-model-choice, index-and-access-path-choice
---
## When
Preconditions: Queries vary by parameter or are written by many people, table statistics are refreshed on a schedule you know, and you can capture a plan for any slow query. [own: all three decide whether to trust the optimizer]
Scale: Hand-pinned plans start to cost more than they save once a query joins more than 3 tables or its data volume changes by an order of magnitude a year. [own: assuming each pin costs a review per data shape change]
## Choose
- Keep a declarative layer so the engine picks join order and operators per data size; the same text then improves when statistics or the engine improve. [cite: ddia2:ch03] [tools: db-postgres]
- Understand the optimizer as a rule-driven search over equivalent plans that remembers sub-results in a memo and discards branches costlier than the best plan so far. [cite: paper:cascades]
- Check that the required output order of a query is a property the search tracks, so an index scan that gives sorted rows can beat a sort. [cite: paper:cascades]
- Treat the stages of parse, rewrite, optimize and execute as separate places to look when a plan is wrong. [cite: paper:architecture-of-a-database-system]
- Pin a plan or add a hint only for one measured query and record the reason and review date. [own: a pin outlives the data shape that justified it]
- Expect cardinality errors to compound across joins, since each join estimate builds on the previous one and on per-column statistics that treat columns as independent; collect multi-column statistics where predicates are correlated. [cite: paper:overview-query-optimization-relational]
- When you must add a custom operator or access method, prefer an optimizer where it arrives as a rule plus a cost function rather than a change to the search engine. [cite: paper:volcano-optimizer-generator]
## Avoid
- Rewriting a query by hand to dodge the optimizer before looking at its estimates against actual row counts. [own: the usual cause is stale statistics, which a rewrite does not fix]
- Embedding access order in application loops over a store that offers joins. [cite: ddia2:ch03]
## Trade-offs
A declarative layer gives adaptivity and loses predictability: a plan can change after a statistics refresh. Pinning gives stability and loses adaptation.
## Failure modes
- Plan regression after statistics change. Detect it with per-query latency against its baseline and plan hash changes.
- Estimate errors compounding in joins. Detect it with estimated against actual rows differing by 10 times or more in the plan.
## Alternatives
- Planner-trust rules in db-postgres with plan capture.
- Hand-coded access in a key-value tier on cache-redis.
- Rule-based rewrite only without costing; none in tree.
