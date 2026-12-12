---
id: partition-count-and-size-targets
cite: paper:cockroachdb
evidence: moderate
thresholds: derived
decision: how many partitions to create up front and what size band triggers a split or merge
tools: none
related: partitioning-and-rebalancing, shard-assignment-function, shard-key-choice-by-access-pattern, auto-sharding-service, hot-key-and-skew-mitigation
---
## When
Preconditions: Data is split into partitions that move between nodes as units, and you know current data size, growth per month, node count with its expected maximum, and the per-node disk and CPU limits. [own: the maximum node count bounds how many pieces are useful]
Scale: Planning for up to 40 nodes and 10 partitions per node needs 400 partitions; 4 TB over 400 partitions is 10 GB each. [own: 40 x 10 = 400 and 4000 GB / 400 = 10 GB]
## Choose
- Size partitions so that moving one takes minutes, not hours: divide the usable transfer rate into the partition size and require the result under the time you accept for a rebalance step. [own: 10 GB at 100 MB/s is about 100 s]
- Let the range-based system split a partition automatically when it exceeds an upper size and merge below a lower one, keeping a gap between them so a partition does not flap. [own: the anti-flap gap is our rule, the paper describes range splitting]
- With a fixed partition count, choose it from the largest node count you plan for; the ratio per node is in partitioning-and-rebalancing. [own: pointer to the sibling card for the ratio]
- Also split on sustained load, not only size, so a small hot partition can be divided; router map refresh is covered in partitioning-and-rebalancing. [cite: paper:cockroachdb]
- For a range-partitioned store that starts empty, pre-split into an initial set of ranges when the key distribution is known; otherwise the first partition takes every write until its first split. [cite: ddia1:ch06]

## Avoid
- Starting with one partition per node and no room to move load. [own: adding a node then requires splitting everything at once]
- Millions of tiny partitions each with its own consensus group or file handles. [own: per-partition overhead then dominates the useful work]
## Trade-offs
Many small partitions rebalance smoothly and cost metadata and per-partition overhead. Few large ones are cheap to track and slow to move. Reverse (re-split) when the largest partition exceeds a node's share of the time budget for a move, or when metadata size or heartbeat cost shows up in node CPU.

Reversal trigger: Split a partition at about 10 GB or when it takes over 50% of its node's throughput; merge below 1 GB. [own: 10 GB splits finish in minutes, which keeps rebalances cheap]

## Failure modes
- Split storm after a bulk load. Detect with split count per hour and queue depth of pending moves.
- Flapping between split and merge. Detect with the same range changing size class repeatedly in a day.
- Router with stale map sends requests to the wrong node. Detect with misroute and redirect counts per client.
## Alternatives
- Hash-slot sharding on cache-redis, fixed 16384 slots in its cluster mode, no automatic split.
- External shard manager per auto-sharding-service; none in tree as a module.
