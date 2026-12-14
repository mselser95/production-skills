---
id: partitioning-and-rebalancing
cite: paper:dynamo
evidence: moderate
thresholds: derived
decision: whether to partition data, by hash or by range, and how to rebalance without a storm
tools: db-postgres, broker-kafka
related: btree-vs-lsm, cross-service-transactions, blob-and-object-storage, hot-key-and-skew-mitigation, load-balancing-strategy, load-parameters-and-scaling-path, multi-region-write-topology, multi-tenancy-data-isolation, shard-assignment-function, sharded-secondary-indexes-and-routing, time-series-storage, unique-id-generation, read-repair-and-anti-entropy-cadence, shard-key-choice-by-access-pattern, partition-count-and-size-targets, small-object-packing-and-in-memory-index, consumer-group-timeouts-and-rebalance-policy
---
## When
Preconditions: One node cannot hold the working set or write rate after vertical scaling and replicas, and you know whether access is by point key or by range scan. [own: exhaustion-first rule is our practice]
Scale: Consider it when one node stays above 70 percent of CPU, disk or memory at peak with no cheaper fix. [own: planning figure from our sizing practice]
## Choose
- Delay partitioning: scale up, add replicas and archive old data first, since each partition adds cross-partition cost. [own: sequencing rule derived from operating practice] [tools: db-postgres]
- Hash partitioning for uniform spread under point access; range partitioning when scans over contiguous keys matter. [cite: paper:dynamo] [cite: paper:bigtable]
- Use consistent hashing so a membership change moves only a small share of keys. [cite: paper:consistent-hashing-random-trees]
- Prefer many fixed partitions, more than nodes, assigned to nodes, over random per-node tokens: the system in the Dynamo paper moved to fixed equal-size partitions for easier rebalancing. [cite: paper:dynamo]
- For numbered buckets with no memory, a jump-style hash balances evenly but only supports removal from the end. [cite: paper:fast-minimal-memory-consistent]
- For range partitions, split ranges that grow or heat and keep a metadata layer for placement. [cite: paper:bigtable] [cite: paper:foundationdb] [cite: paper:cockroachdb]
- Make the partition the unit of transaction: keep what changes together inside one entity group. [cite: paper:megastore]
- Reverse to fewer, larger partitions when cross-partition transactions dominate the workload. [own: reversal rule from operating practice]
- Make replica placement failure-domain aware: state rules such as copies in different racks against a hierarchy of rows, cabinets and shelves, so one rack loss cannot take every copy. [cite: paper:crush]
- Let the storage nodes carry out a rebalance themselves: when the cluster map changes, the nodes holding the affected groups copy data to the new owners peer to peer and clients refresh their map and retry, so no coordinator sits in the data path; throttle that recovery traffic against client traffic. [cite: paper:ceph-distributed-file-system]
## Avoid
- A monotonically increasing shard key, such as a time-ordered id, which sends all writes to one partition. [own: standard hot-spot reasoning for sequential keys]
- Raising a log topic's partition count while per-key order matters: keys remap and order breaks. [own: broker behaviour known from its documentation] [tools: broker-kafka]
- Expecting native table partitioning to scale out: it stays on one node. [own: engine behaviour known from its documentation] [tools: db-postgres]
- Moving data at full speed during peak; throttle rebalancing. [own: operating practice from past incidents]
## Trade-offs
Hash spreads load but kills range scans. Range supports scans but risks hot ranges and needs splits. More partitions smooth rebalancing but add metadata and cross-partition cost.

Reversal trigger: Move from hash to range partitioning when over 30% of queries are range scans on the key [own: assuming one scan in three fans out to every hash partition, scatter cost hits a third of reads; the query log's scan share times shard count prices it]; rebalance when a node's request load deviates by more than 15% from the fleet average, the out-of-balance line Dynamo used [cite: paper:dynamo §6.2]. Random tokens alone do not reach that line cheaply: in a seeded ring simulation of 10 equal nodes the mean worst node was 196% over the mean at 1 token per node, 22% at 64, 11% at 256 and 8% at 512, and 95% of rings stayed within 15% only from 512 tokens per node (1,024 at 100 nodes, 512 to 1,024 by seed), while a joining node moved the ideal 1/(N+1) of the keys on average at every token count; a fixed-partition layout with a multiple of the node count as partitions was exactly even, so give each node hundreds of tokens or use fixed partitions, and measure per-node load on the real ring [cite: bench:consistent-hash-token-balance].

## Failure modes
- A hot key saturates one node. Detect it with per-partition request rate above 3 times the median. [own: threshold is our heuristic]
- Rebalancing starves live traffic. Detect it with p99 latency rise during data movement.
- Skewed sizes. Detect it with max to median partition size above 2. [own: threshold is our heuristic]
## Alternatives
- Table partitioning on one node, in db-postgres.
- Keyed log partitions, in broker-kafka.
- Sharded collections with a balancer, in db-mongo.
