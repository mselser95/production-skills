# Cache-aside with delete-on-write

The application owns the cache. A reader looks in the cache, on a miss reads the origin and fills the cache. A writer commits to the origin and then DELETES the key; it never writes the new value into the cache.

Reference subject: `aside`. Vectors: `patterns/vectors/aside.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. [as.a] Order on write: commit to the origin first, delete second. A delete before the commit lets a reader repopulate the old value between the two.
2. [as.b] A write never sets the cache. Two writers whose invalidations reach the store in either order must leave the key absent, never the older value.
3. [as.c] A fill that began before an invalidation must be refused. The guard is a lease handed out on the miss and voided by the delete: the fill is accepted only while its lease is still the key's lease. A reader that misses while another holds a live lease is told it is HELD: it loads from the origin, serves its caller, and does not fill. A lease expires (a store setting), so a reader that died holding it blocks fills only that long. With no guard (`guard: none`) the stale-set race below is open.
4. [as.d] A failed commit invalidates nothing. A failed or lost delete is not an error to the caller; the TTL is the bound.
5. [as.e] Every filled key has a TTL. It is the only thing that heals a delete that never arrived.
6. [as.f] Fail open: an unreachable store is a miss for reads and a no-op fill, never a failed request. A fill the store loses silently costs a later origin read and nothing else.

## Store requirements

Rule 3 needs one ATOMIC compare-and-set from the store: "write this value only if the lease issued on my miss is still the key's current lease; a delete voids every lease on the key".
- memcached: the meta commands (a miss that vivifies the item returns a win flag and a CAS token, a delete marks it invalidated, the set carries the CAS token), or classic `gets` / `cas` with `add`. The cache-memcached module's README describes the lease flags.
- Redis / Valkey: a server-side script, or WATCH / MULTI / EXEC around a lease or version key. cache-redis provides `fill_if_lease`: a function the application role may call by name (no script upload, no WATCH/MULTI): take the lease with `SET lease token NX PX`, fill with `fill_if_lease`, and let a write void the lease with one `DEL` of the value and lease keys, named with one shared hash tag so they sit in one slot on a cluster (cluster mode itself is not run). Proven on the pinned server by cache-redis's `cache-guards-live.sh` (the stale-set race, a late setter with an old token, a duplicate fill). A Redis without that function: a script or WATCH / MULTI, otherwise the race is bounded only by the TTL.
- Without the primitive configure `guard: none`: the race is open and a stale value is served for at most the TTL (vector `aside.unguarded-stale-set-heals-at-ttl`). The TTL is then the whole consistency bound, so size it from the staleness budget.
The fake store implements the primitive as `lease_get` / `set_with_lease`. It models eviction only when a vector injects it (the `evict` step; nothing is ever evicted by itself) and not the real servers' time resolution (see `vectors/SCHEMA.md`, "Fake store versus real servers").

## Failure modes

- Stale-set race: the reader read the origin, a writer committed and deleted, the reader then fills the old value. The lease (or version guard) refuses that fill. Vector `aside.stale-set-race-without-guard-leaves-stale-value` keeps the broken behaviour on record.
- Lost delete: the key keeps the old value until the TTL expires.
- Writer sets instead of deleting: two racing writers leave the older value cached.
- Delete before commit: a reader between the two steps fills the old value.

## Bound

Guard on and every delete arrives: no stale fill survives the race. A lost delete, or no guard: stale for at most the TTL.

## Vectors

- `aside.miss-fills-then-hits`: a miss reads the origin and fills with the TTL; the next read is a hit
- `aside.write-deletes-never-sets`: a write commits and deletes the key; it never puts the new value in the cache
- `aside.stale-set-race-closed-by-lease`: a reader that read before a write cannot fill after it: the delete voided its lease
- `aside.stale-set-race-without-guard-leaves-stale-value`: FAILURE MODE: with no lease the same interleaving leaves the old value cached until the TTL
- `aside.delete-after-commit-not-before`: a reader running between the commit and the delete never leaves the old value behind
- `aside.racing-writers-never-leave-the-older-value`: two writers whose invalidations arrive in either order leave the cache empty, never the older value
- `aside.lost-delete-heals-at-ttl`: a delete that never reaches the store leaves a stale value for at most the TTL
- `aside.store-outage-never-fails-a-read`: an unreachable store is a miss: the read is served from the origin and nothing is filled
- `aside.failed-commit-invalidates-nothing`: a write that failed to commit leaves the cache as it was
- `aside.second-reader-does-not-steal-the-lease`: a reader that misses while another holds the lease is told it is held: it loads but does not fill, and the holder's fill is accepted
- `aside.dead-lease-holder-expires`: a reader that died holding the lease blocks fills only until the lease expires (a fake-store setting, 10000 ms here)
- `aside.unguarded-stale-set-heals-at-ttl`: FAILURE MODE, the specified fallback when the store cannot do the guarded fill: the stale value is served until the TTL and not longer
- `aside.dropped-fill-is-not-an-error`: a fill the store silently loses costs a later origin read and nothing else
- `aside.failed-delete-is-not-an-error`: a delete the store refuses never fails the write: the commit stands, the failure is counted and the stale entry heals at the TTL
