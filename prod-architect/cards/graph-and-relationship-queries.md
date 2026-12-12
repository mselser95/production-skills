---
id: graph-and-relationship-queries
cite: ddia2:ch03
edition: 2e
evidence: moderate
thresholds: derived
decision: whether relationship traversals run in the relational store, a cache-backed edge store, or a dedicated graph database
tools: db-postgres, cache-redis
related: data-model-choice, authorization-model-choice, index-and-access-path-choice, cache-aside-and-invalidation, vertex-centric-graph-processing
---
## When
Preconditions: You know the typical traversal depth d, the average fan-out f per hop, the edge count, and whether queries are neighbourhood lookups or variable-length path searches. [own: edges examined grow as f to the power d, so f and d decide cost]
Scale: A traversal examines about f^d edges: f = 50 at depth 3 is 125000, at depth 4 is 6.25 million, so depth 4 and beyond moves from milliseconds to seconds. [own: arithmetic, ignores overlap between branches]
## Choose
- Model edges as a table (source, target, type, created) with composite indexes in both directions; each index costs roughly edges x (key bytes + about 16 bytes overhead), so 100 million edges with 16-byte keys is about 3 GB per index. [own: size estimate, check on your engine] [tools: db-postgres]
- Use recursive queries for bounded depth, and cap depth and result count in the query text. [own: the f^d growth makes an uncapped query a denial of service] [tools: db-postgres]
- For read-heavy social-style graphs serve one-hop neighbour lists from a cache keyed by node, invalidated on edge writes. [cite: paper:tao] [tools: cache-redis]
- Precompute reachability or closures only when edge writes are rare, since each write can touch every pair across it. [own: update cost grows with the number of affected pairs]
- Adopt a dedicated graph engine only if variable-length path queries over deep graphs are the main workload and indexed relational p99 misses your budget at depth 4 or more. [own: adoption trigger tied to the f^d cost]
- Authorization relations are a graph problem with latency needs; see authorization-model-choice. [own: authorization checks are multi-hop relationship traversals with a latency budget, which that card sizes]
- For an iterative computation over the whole graph that does not fit one machine, use vertex-local steps exchanging messages between supersteps instead of repeated joins over the edge set. [cite: paper:pregel]
## Avoid
- Unbounded recursion in production queries. [own: runaway cost per the f^d growth]
- Super-nodes with millions of edges returned in one query; paginate by edge cursor. [own: one node's fan-out dominates the total]
## Trade-offs
A second store adds synchronisation and consistency work; a relational edge table adds join cost with depth. Reverse to a graph engine when measured p99 after indexing misses the budget on path-shaped queries.

Reversal trigger: Move traversals to a graph database when queries need over 4 hops or the join cost passes 100 ms at p95 in the relational store. [own: four hops multiply a join's fan-out beyond planner estimates]

## Failure modes
- Hub node blows up a traversal. Detect with rows examined per query and the maximum edge count per node.
- Stale neighbour cache. Detect with hit ratio plus a mismatch rate from a sampled recheck against the database.
- Cycles produce unbounded results. Detect with a counter of queries that hit the depth cap.
## Alternatives
- Edge table in a relational store, built with db-postgres.
- Cached adjacency lists, built with cache-redis.
- Dedicated graph database: none in tree.
