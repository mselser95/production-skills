---
id: interleaved-hierarchical-schema
cite: paper:f1-distributed-sql
evidence: moderate
thresholds: derived
decision: whether a sharded relational schema stores child rows physically clustered under their root row, so that the common transactions and joins stay on one shard
tools: db-postgres, db-mysql
related: transaction-scope-and-entity-groups, data-model-choice, sharded-secondary-indexes-and-routing
---
## When
Preconditions: Most reads and writes start from one root entity (a customer, an account, a tenant) and touch its children, and the data is or will be split across shards. [own: one dominant root makes clustering pay]
Scale: Worth designing for when a single node no longer holds the data or the write rate, and at least 80 % of transactions name a single root key. [own: below 80 % cross-root work dominates anyway]
## Choose
- Give every child table a primary key that starts with its root's key, so children sort next to their root and land on the same shard. [cite: paper:f1-distributed-sql]
- Keep a transaction inside one root when you can; it then avoids a cross-shard commit protocol and its extra round trips. [cite: paper:f1-distributed-sql]
- Expect higher per-statement latency than a single-node database, and design the application to batch reads and issue independent queries in parallel. [cite: paper:f1-distributed-sql]
- Use optimistic transactions for long user-facing edits, which read without locks and validate at commit, so a slow client holds no locks. [cite: paper:f1-distributed-sql]
- On a single-node or few-shard relational database, get the same locality with a composite primary key led by the tenant or root id and a partitioning key equal to it. [own: the leading key drives both locality and routing] [tools: db-postgres, db-mysql]
- Store a small bundle of rarely queried child fields as one structured column when it is always read with its parent. [cite: paper:f1-distributed-sql]
## Avoid
- A hierarchy for data that is queried mostly across roots (global leaderboards, cross-customer reports); serve those from a separate derived store. [own: cross-root scans touch every shard]
- Picking a root that changes over time, such as a team membership that moves; moving a subtree is a multi-row migration. [own: the root key is baked into every child key]
- Deep hierarchies where one root grows to millions of children, creating a hot shard that cannot split below the root. [own: a root and its children cannot be divided]
```sql
CREATE TABLE customer (customer_id bigint PRIMARY KEY, name text NOT NULL);
CREATE TABLE invoice (
  customer_id bigint NOT NULL REFERENCES customer,
  invoice_id  bigint NOT NULL,
  total       numeric(18,2) NOT NULL,
  PRIMARY KEY (customer_id, invoice_id)
) PARTITION BY HASH (customer_id);
```
## Trade-offs
Clustering by root makes the common path one shard and keeps cross-shard commits rare, but it hard-codes one access pattern into the keys and makes cross-root queries scatter. Reverse when the dominant access stops being per root: add a derived store for the new pattern first, and change keys only if it becomes the main path.

Reversal trigger: Drop interleaving when over 30% of queries cross root rows or a single root's subtree exceeds 4 GB. [own: a 4 GB subtree outgrows one shard's split unit]

## Failure modes
- Cross-root transactions creep up as features land. Detect with the share of transactions touching more than one root key.
- One root becomes huge and hot. Detect with rows and requests per root key, top 10.
- Latency regressions from serial remote reads. Detect with statements per request and their serial depth from traces.
## Alternatives
- Single-node relational database with composite keys, built with db-postgres or db-mysql: wins until one node is not enough.
- Document store with the root as one document, built with db-mongo: wins when children are always read whole with the root.
- Distributed SQL with native interleaving: none in tree.
