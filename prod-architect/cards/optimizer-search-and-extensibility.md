---
id: optimizer-search-and-extensibility
cite: paper:volcano-optimizer-generator
evidence: strong
thresholds: derived
decision: whether to adopt an existing planner or build a rule-driven one for your own query language, and how its search and statistics should be bounded
tools: db-postgres, db-clickhouse
related: declarative-queries-and-optimizer-search, query-planner-trust-and-limits, analytical-query-execution, index-and-access-path-choice
---
## When
Preconditions: You expose a query or pipeline language of your own (a rules engine, a filter DSL, a data-product API) whose cost varies by orders of magnitude with execution order, and you can measure row counts of its inputs. [own: without measured inputs there is nothing for a cost model to use]
Scale: Queries with more than about 6 joined inputs, or a rule set above a few dozen rewrites, are where hand-ordered execution stops being maintainable. [own: planning figure assuming one engineer can reason about 6 inputs]
## Choose
- Separate logical rewrite rules (algebra equivalences) from implementation rules (physical operators) in a table of rules, so adding an operator does not rewrite the search. [cite: paper:volcano-optimizer-generator]
- Model required physical properties, such as sort order, as part of what a plan must deliver, with an enforcer operator that adds the property when a cheaper plan lacks it. [cite: paper:volcano-optimizer-generator]
- Search goal-first from the top with memoised sub-results and a cost upper bound that prunes plans already worse than the best found. [cite: paper:volcano-optimizer-generator]
- Enumerate join orders by dynamic programming over subsets of inputs, keep the best plan per subset and per interesting sort order, and cap the width above which a heuristic takes over. [cite: paper:overview-query-optimization-relational]
- Feed the cost model with per-column distinct counts and histograms, and refresh them after bulk loads; the estimate's error multiplies across joins. [cite: paper:overview-query-optimization-relational] [tools: db-postgres]
- Treat parse, rewrite, optimize and execute as separate places to look when a plan is wrong. [cite: paper:architecture-of-a-database-system]
- Log estimated against actual row counts for every plan node in production and treat a gap above 10x as a defect report on statistics, not on the search. [own: the 10x trigger is a planning heuristic, assuming plans flip near such an error]
## Avoid
- Building a new optimiser when a database already speaks your workload; reuse its planner and give it the statistics it needs. [own: an optimiser is years of tuning, a reused planner is one query]
- A search with no budget: exhaustive search over many inputs grows exponentially in the number of joins. [cite: paper:overview-query-optimization-relational]
## Trade-offs
Volcano's search precedes Cascades, which reworks it; see declarative-queries-and-optimizer-search for the declarative-versus-hand-coded access decision. Rule-driven search adds extensibility at the cost of search time and a larger space to debug; fixed hand-ordered plans cost nothing at run time and stop scaling once the rule count grows. Reverse to a fixed plan when queries are few, shapes never change and a plan test pins the order.

Reversal trigger: Build your own planner only when over 20% of queries need rules the adopted planner cannot express; bound search to 1 s per plan. [own: a fifth of queries unsupported is a roadmap, not an edge case]

## Failure modes
- Plan flip after statistics refresh. Detect with plan-hash change count per query and latency by plan hash.
- Optimisation time dominates short queries. Detect with planning time as a share of total query time.
## Alternatives
- Use the planner of the database for the query shapes it supports, built with db-postgres.
- Columnar engine with its own optimiser for scans and aggregates, built with db-clickhouse.
- Open-source rule-based optimiser framework: none in tree.
