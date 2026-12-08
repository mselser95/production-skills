# Two tiers: process-local L1 and shared L2

Each process keeps a small local cache (L1) in front of a shared store (L2). A write invalidates L2 and tells the other processes through a bus that may lose messages.

Reference subject: `two_tier`. Vectors: `patterns/vectors/two_tier.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. [tt.a] L1 is bounded by entry count. An implementation also weighs by bytes; the vectors pin the count.
2. [tt.b] L1 entries expire: ttl <= `l1_ttl_ms`, and an L1 entry copied from L2 never outlives that L2 entry (it takes the L2 remaining life when that is shorter). The reference refuses `l1_ttl_ms` above `l2_ttl_ms`.
3. [tt.c] The L2 fill is guarded like cache-aside's: lease on the miss, voided by the delete. A refused fill fills NEITHER tier, so a reader that loaded before a write cannot leave the old value in L2 or in its own L1. A reader told the lease is held loads and serves without filling.
4. [tt.d] A write commits, deletes the L2 key, drops the writer's own L1 entry (before anything on the bus can fail), then publishes the invalidation.
5. [tt.e] The bus is best effort: a message may be lost or DELAYED. Neither changes the bound: an L1 entry's staleness is at most min(`l1_ttl_ms`, the remaining life of its L2 entry), whatever the bus does. A delayed message that arrives inside that bound clears the entry when it arrives.
6. [tt.f] A second read in one process is served by L1 and does not touch L2.
7. [tt.g] A read that misses L1 and hits L2 copies the entry into this process's L1, for the time rule 2 allows, and is served from L2 that once; the next read in that process is served by L1.

## Store requirements

Rule 3 needs the atomic lease-guarded fill (see cache-aside's "Store requirements"). cache-redis provides `fill_if_lease` for the second-tier fill (the same sequence as cache-aside). It does not provide the invalidation bus: pub/sub and client tracking are denied to the application role, so a lost or delayed bus message stays bounded by the TTLs below.
Without it configure `l2_guard: none`: a reader that loaded before a write leaves the old value in L2 for the whole L2 TTL, and every process copies it into L1 on each L2 hit (vector `two_tier.unguarded-l2-fill-leaves-the-old-value-until-the-l2-ttl`).

## Failure modes

- L1 without TTL: a lost bus message means stale forever.
- L1 filled with the full L1 TTL from a nearly expired L2 entry: L1 outlives L2 and the bound is silently doubled.
- Writer keeps its own L1 entry: the writer reads its own old value.
- Unbounded L1: memory grows with the key space.

## Bound

Lost or delayed bus message: at most `l1_ttl_ms` (and never past the L2 entry's life). Lost bus message AND lost L2 delete: at most `l2_ttl_ms`. Unguarded L2 fill: at most `l2_ttl_ms` after any racing write.

## Vectors

- `two_tier.second-read-is-served-by-l1`: the second read in one process never reaches the shared store
- `two_tier.l2-hit-fills-l1`: a second process reads the shared tier once, then its own L1
- `two_tier.write-invalidates-every-l1-through-the-bus`: a write deletes the shared entry and the other process's L1 entry via the bus
- `two_tier.lost-bus-message-is-bounded-by-the-l1-ttl`: when the invalidation message is lost the other process serves the old value until its L1 TTL, and not a moment longer
- `two_tier.l1-never-outlives-its-l2-entry`: with both the shared delete and the bus message lost, staleness is still bounded by the L2 TTL because L1 inherits the remaining life
- `two_tier.l1-is-bounded`: an L1 never holds more than l1_max_entries entries
- `two_tier.writer-sees-its-own-write-at-once`: the writing process drops its own L1 entry before anything else can fail
- `two_tier.l1-longer-than-l2-is-refused`: an L1 TTL above the L2 TTL is refused: L1 could outlive the entry it copies
- `two_tier.stale-l2-fill-is-refused-by-the-lease`: a reader that loaded before a write cannot fill L2 (or its own L1) after it
- `two_tier.unguarded-l2-fill-leaves-the-old-value-until-the-l2-ttl`: FAILURE MODE, the specified fallback without a guarded fill: the stale value sits in L2 for the whole L2 TTL and is copied into L1 each time
- `two_tier.delayed-invalidation-is-bounded-by-the-l1-ttl`: a bus message delayed past the L1 TTL changes nothing: the L1 entry expires on its own, so the bound holds whatever the bus does
- `two_tier.delayed-invalidation-arriving-in-time-clears-l1`: a delayed message that arrives inside the L1 TTL clears the L1 entry when it arrives
- `two_tier.a-reader-told-the-lease-is-held-fills-neither-tier`: a reader told the lease is held loads and serves, fills neither the shared tier nor its own L1, and goes back to the shared tier on its next read
