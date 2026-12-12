---
id: shard-assignment-function
cite: paper:fast-minimal-memory-consistent
evidence: moderate
thresholds: derived
decision: which function or map assigns a key to a shard so that adding capacity moves as little data as possible
tools: db-postgres
related: partitioning-and-rebalancing, hot-key-and-skew-mitigation, auto-sharding-service, shard-key-choice-by-access-pattern, partition-count-and-size-targets
---
## When
Preconditions: You know whether shards are interchangeable and numbered, whether keys need range scans, how often capacity changes per year, and whether the client or a router holds the routing logic. [own: each fact selects one branch below]
Scale: Matters once rebalancing a shard set moves more than a few percent of the data per capacity change. [own: a small set can move everything and nobody notices] Numeric bar: over 10% of data moved per capacity change. [own: a tenth of data moved takes hours to copy]
## Choose
- For stateful in-memory servers with shifting skew, assign hashed key ranges from a central assigner that rebalances on measured load, rather than fixing the mapping in each client. [cite: paper:slicer]
- Use jump consistent hashing when shards are numbered 0 to n-1, grow only by appending, and the caller can know n: it needs no memory, and growing from n to n+1 moves only the 1/(n+1) share of keys that land on the new shard. [cite: paper:fast-minimal-memory-consistent]
- Prefer a ring or a lookup table when any shard may be removed or weighted, because the jump function can only drop the last numbered bucket. [cite: paper:fast-minimal-memory-consistent]
- Prefer ordered key ranges with a replicated shard map when range scans, hot-range splitting and moving ranges between storage teams matter; the unbundled transactional store does it with a data distributor. [cite: paper:foundationdb]
- Hash the shard key before applying any function when keys are sequential. [own: monotone ids otherwise pile writes onto the newest range]
- Version the shard map and let routers refuse requests stamped with an older version. [own: stale routers keep writing to the old owner during a move]
- On a ring, give each shard several points (on the order of the logarithm of the shard count) rather than one, so shares come out close to equal; a joining or leaving shard then moves only the keys of the arcs it gains or loses. [cite: paper:consistent-hashing-random-trees]
- For a lookup table, let each shard claim slots in turn from its own pseudo-random preference order; with a prime table size far above the shard count (65537 in the paper) shares are nearly equal, and a membership change remaps a small fraction of slots, though more than a ring would. [cite: paper:maglev]
- For placement over many storage devices, compute location from a compact hierarchical map plus placement rules, so clients find data with no central lookup and a map change moves little data. [cite: paper:crush]
- Put a fixed set of placement groups between keys and devices: hash the object key to a group, then map groups to devices with the placement function, so a device change moves whole groups and not individual keys, and the group is also the unit of replication and recovery; choose the group count well above the device count so shares stay even. [cite: paper:ceph-distributed-file-system]
## Avoid
- Assigning with key hash modulo shard count: going from 10 to 11 shards keeps about 1/11 of keys in place against 10/11 under jump hashing. [own: arithmetic from remainders repeating every 110 keys]
- Letting the replica count follow the bucket number; replication placement needs its own rule. [own: the function maps a key to one bucket only, replicas are outside it]
- Using the language runtime's default object hash for placement: it can return different values in different processes, so two services place one key differently; fix a documented hash function. [cite: ddia1:ch06]

## Trade-offs
Range maps cost a metadata service and routing hops, and buy scans and splits. Hash functions cost nothing in memory and lose range locality.

Reversal trigger: Move from modulo to consistent or directory assignment when a capacity change moves over 10% of keys; use a directory when keys move for balance weekly. [own: a tenth of data moved per change is hours of copying]

## Failure modes
- Router with stale map. Detect with misrouted-request counter per shard.
- One shard hot while others idle. Detect with per-shard request rate spread (max over median).
- Rebalance saturates the network. Detect with bytes moved per hour against the budget.
## Alternatives
- Postgres partitioning by range or hash, db-postgres: wins for a single node or a few.
- Ring or directory service: none in tree.
