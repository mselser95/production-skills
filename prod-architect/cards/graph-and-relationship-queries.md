---
id: graph-and-relationship-queries
cite: ddia2:ch03
edition: 2e
evidence: moderate
thresholds: derived
decision: whether relationship traversals run in the relational store, a cache-backed edge store, or a dedicated graph database
tools: db-postgres, cache-redis
related: data-model-choice, authorization-model-choice, index-and-access-path-choice, cache-aside-and-invalidation
---
## When
Preconditions: You know the typical traversal depth, the fan-out per hop, the edge count, and whether queries are neighbourhood lookups or variable-length path searches. [own: intake checklist, a judgement call of this card]
Scale: Up to about 100 million edges and depth of 3 hops, a relational edge table with indexes on both ends is enough. [own: planning bound, verify with your data]
## Choose
- Model edges as a table (source, target, type, created) with composite indexes in both directions. [own: baseline design, a judgement call of this card] [tools: db-postgres]
- Use recursive queries for bounded depth (up to 5 hops) and cap the depth and result count in the query. [own: bounds protect the server, a judgement call of this card] [tools: db-postgres]
- For read-heavy social-style graphs serve one-hop neighbour lists from a cache keyed by node with write-through invalidation. [cite: paper:tao] [tools: cache-redis]
- Precompute transitive closures or reachability only when the write rate is below about 10 edge changes per second per subgraph. [own: planning figure, a judgement call of this card]
- Adopt a dedicated graph engine only if variable-length path queries over deep graphs are the main workload. [own: adoption trigger, a judgement call of this card]
- Authorization relations are a graph problem with check latency needs; see authorization-model-choice. [own: cross-reference, a judgement call of this card]
## Avoid
- Unbounded recursion in production queries. [own: runaway cost, a judgement call of this card]
- Super-nodes with millions of edges served in one query; paginate by edge cursor. [own: skew, a judgement call of this card]
## Trade-offs
A second store adds sync and consistency work; a relational edge table adds join cost at depth. Reverse to a graph engine when p99 traversal exceeds 200 ms at 4 or more hops after indexing, and the workload is path-shaped.
## Failure modes
- Traversal blow-up from a hub node. Detect with rows examined per query and the max edge count per node.
- Stale neighbour cache. Detect with cache hit ratio with mismatch rate from a sampled recheck.
- Cycles produce infinite results. Detect with depth-limit hit counter.
## Alternatives
- Edge table in a relational store, built with db-postgres.
- Cached adjacency lists, built with cache-redis.
- Dedicated graph database: none in tree.
