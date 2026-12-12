---
id: auto-sharding-service
cite: paper:slicer
evidence: moderate
thresholds: derived
decision: whether in-memory or stateful application servers get their keys by a fixed hash in each client, or from a central assigner that moves key ranges by measured load and tells clients where each key lives
tools: infra-kubernetes, cache-redis
related: shard-assignment-function, hot-key-and-skew-mitigation, fencing-tokens-and-exclusive-ownership, shard-key-choice-by-access-pattern, partition-count-and-size-targets
---
## When
Preconditions: Servers keep per-key state in memory (sessions, caches, aggregates) so routing a key to the same server matters, load per key is uneven and changes over hours, and servers come and go with deploys. [own: affinity plus skew plus churn is the case]
Scale: Consider a central assigner once the busiest server runs above 2x the mean load for long periods, or once more than about 20 servers share the keyspace; below that, consistent hashing in the client is enough. [own: 2x imbalance wastes half the fleet's headroom]
## Choose
- Hash application keys into a large fixed keyspace and assign contiguous ranges of it, not individual keys, to servers, so the assignment stays small whatever the key count. [cite: paper:slicer]
- Let a central component compute assignments from load reports and push them to clients and servers, so rebalancing reacts to measured load rather than to hash luck. [cite: paper:slicer]
- Split hot ranges and replicate very hot keys across several servers, and merge cold ranges, keeping total moves per round small. [cite: paper:slicer]
- Offer an exclusive-assignment mode backed by leases only for workloads that break if two servers own a key at once; default to the cheaper eventual mode. [cite: paper:slicer]
- Let clients keep routing on the last known assignment if the assigner is down, so the assigner is off the data path. [own: control-plane outage must not stop serving]
- Cap the share of keys moved per rebalancing round, because each move costs a cold cache on the new owner. [own: moved keys miss on their new server] [tools: cache-redis]
- Avoid a per-object allocation table at very large object counts; a computed placement keeps the metadata to the map and its rules, not one entry per object. [cite: paper:crush]
## Avoid
- Modulo hashing over the current server count; a resize remaps nearly every key. [own: changing n changes almost every k mod n]
- Rebalancing on short load spikes; moving ranges every minute churns caches more than the imbalance costs. [own: churn cost exceeds transient skew cost]
- Assuming exclusive ownership without fencing in the storage layer, when two owners would corrupt data. [own: lease expiry and pauses still overlap]
- Letting automatic failure detection trigger automatic rebalancing: a node that is only slow gets its partitions moved, the move adds load to it and to the network and can cascade; require an operator to confirm moves or damp the trigger. [cite: ddia1:ch06]

## Trade-offs
A central assigner balances load and handles hot keys, at the cost of a control service, a client library and assignment metadata to distribute. Client-side consistent hashing needs no control plane but cannot react to measured skew. Reverse toward client hashing when load is even and server count stable; reverse toward an assigner when the hottest server repeatedly sets fleet capacity.

Reversal trigger: Replace client-side hashing with a central assigner when the busiest shard carries over 2 times the mean load for 1 hour, or a single key exceeds 5% of total traffic. [own: twice the mean is where one shard saturates before the others reach half]

## Failure modes
- Assignment churn after every deploy cools caches. Detect with keys moved per round and cache hit ratio after each assignment change.
- Stale assignment in clients routes to a departed server. Detect with misrouted request count on servers that no longer own the key.
- Two servers act as exclusive owner during lease handover. Detect with fencing-token rejections at the store.
## Alternatives
- Client-side consistent hashing over a stable fleet, built with service code on infra-kubernetes: wins when load is even.
- Shared external cache instead of in-process state, built with cache-redis: wins when affinity is only for cache warmth.
- Central auto-sharding service: none in tree.
