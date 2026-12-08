# Two tiers: process-local L1 and shared L2

Each process keeps a small local cache (L1) in front of a shared store (L2). A write invalidates L2 and tells the other processes through a bus that may lose messages.

Reference subject: `two_tier`. Vectors: `patterns/vectors/two_tier.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. L1 is bounded by entry count. An implementation also weighs by bytes; the vectors pin the count.
2. L1 entries expire: ttl <= `l1_ttl_ms`, and an L1 entry copied from L2 never outlives that L2 entry (it takes the L2 remaining life when that is shorter). The reference refuses `l1_ttl_ms` above `l2_ttl_ms`.
3. A write commits, deletes the L2 key, drops the writer's own L1 entry (before anything on the bus can fail), then publishes the invalidation.
4. The bus is best effort. A lost message is not detected; the L1 TTL is the bound. A lost L2 delete is bounded by the L2 TTL because L1 inherits it.
5. A second read in one process is served by L1 and does not touch L2.

## Failure modes

- L1 without TTL: a lost bus message means stale forever.
- L1 filled with the full L1 TTL from a nearly expired L2 entry: L1 outlives L2 and the bound is silently doubled.
- Writer keeps its own L1 entry: the writer reads its own old value.
- Unbounded L1: memory grows with the key space.

## Bound

Lost bus message: at most `l1_ttl_ms`. Lost bus message AND lost L2 delete: at most `l2_ttl_ms`.

## Vectors

- `two_tier.second-read-is-served-by-l1`: the second read in one process never reaches the shared store
- `two_tier.l2-hit-fills-l1`: a second process reads the shared tier once, then its own L1
- `two_tier.write-invalidates-every-l1-through-the-bus`: a write deletes the shared entry and the other process's L1 entry via the bus
- `two_tier.lost-bus-message-is-bounded-by-the-l1-ttl`: when the invalidation message is lost the other process serves the old value until its L1 TTL, and not a moment longer
- `two_tier.l1-never-outlives-its-l2-entry`: with both the shared delete and the bus message lost, staleness is still bounded by the L2 TTL because L1 inherits the remaining life
- `two_tier.l1-is-bounded`: an L1 never holds more than l1_max_entries entries
- `two_tier.writer-sees-its-own-write-at-once`: the writing process drops its own L1 entry before anything else can fail
- `two_tier.l1-longer-than-l2-is-refused`: an L1 TTL above the L2 TTL is refused: L1 could outlive the entry it copies
