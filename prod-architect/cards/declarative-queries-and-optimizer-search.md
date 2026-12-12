---
id: declarative-queries-and-optimizer-search
cite: paper:cascades
evidence: strong
thresholds: derived
decision: whether data access goes through a declarative query language with a cost-based optimizer or through hand-written access code, and what the optimizer must track to make that worth it
tools: db-postgres
related: query-planner-trust-and-limits, optimizer-search-and-extensibility, data-model-choice, index-and-access-path-choice
---
## When
Preconditions: Queries vary by parameter or are written by many people, table statistics are refreshed on a schedule you know, and you can capture a plan for any slow query. [own: all three decide whether to trust the optimizer]
Scale: Hand-pinned plans start to cost more than they save once a query joins more than 3 tables or its data volume changes by an order of magnitude a year. [own: assuming each pin costs a review per data shape change]
## Choose
- Keep a declarative layer so the engine picks join order and operators per data size; the same text then improves when statistics or the engine improve. [cite: ddia2:ch03] [tools: db-postgres]
- Understand the optimizer as a rule-driven search over equivalent plans that remembers sub-results in a memo and discards branches costlier than the best plan so far. [cite: paper:cascades]
- Check that the required output order of a query is a property the search tracks, so an index scan that gives sorted rows can beat a sort. [cite: paper:cascades]
- Mix code and relational operators through an API whose calls build a plan instead of running it, so the optimizer sees the whole pipeline, pushes filters and column selection toward the source and can generate code; keep user-defined functions to what no built-in expression can do, because the optimizer cannot see inside a function. [cite: paper:spark-sql]
- Provide the data-parallel pipeline API at the level of whole-collection operations, and let an optimizer rewrite the plan (fusing steps, merging stages) before anything runs; this moves the number of stages out of application code, at the price of the plan no longer matching the code line by line when debugging. [cite: paper:flumejava]
## Avoid
- Rewriting a query by hand to dodge the optimizer before looking at its estimates against actual row counts. [own: the usual cause is stale statistics, which a rewrite does not fix]
- Embedding access order in application loops over a store that offers joins. [cite: ddia2:ch03]
## Trade-offs
A declarative layer gives adaptivity and loses predictability: a plan can change after a statistics refresh. Pinning gives stability and loses adaptation.

Reversal trigger: Hand-write access code only for a path where the optimizer picks a plan more than 10 times slower than the best alternative after statistics are refreshed. [own: ten times slower than the best plan is a defect, not tuning]

## Failure modes
- Plan regression after statistics change. Detect it with per-query latency against its baseline and plan hash changes.
## Alternatives
- Planner-trust rules in db-postgres with plan capture (see query-planner-trust-and-limits for when to trust or pin).
- Hand-coded access in a key-value tier on cache-redis.
- Rule-based rewrite only without costing; none in tree.
