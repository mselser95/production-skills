# Cache-aside with delete-on-write

The application owns the cache. A reader looks in the cache, on a miss reads the origin and fills the cache. A writer commits to the origin and then DELETES the key; it never writes the new value into the cache.

Reference subject: `aside`. Vectors: `patterns/vectors/aside.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. Order on write: commit to the origin first, delete second. A delete before the commit lets a reader repopulate the old value between the two.
2. A write never sets the cache. Two writers whose invalidations reach the store in either order must leave the key absent, never the older value.
3. A fill that began before an invalidation must be refused. Guard options: a lease handed out on the miss and voided by the delete (what the reference does), or a version compare on the stored value. With no guard the stale-set race below is open.
4. A failed commit invalidates nothing. A failed or lost delete is not an error to the caller; the TTL is the bound.
5. Every filled key has a TTL. It is the only thing that heals a delete that never arrived.
6. Fail open: an unreachable store is a miss for reads and a no-op fill, never a failed request.

## Failure modes

- Stale-set race: the reader read the origin, a writer committed and deleted, the reader then fills the old value. The lease (or version guard) refuses that fill. Vector `aside.stale-set-race-without-guard-leaves-stale-value` keeps the broken behaviour on record.
- Lost delete: the key keeps the old value until the TTL expires.
- Writer sets instead of deleting: two racing writers leave the older value cached.
- Delete before commit: a reader between the two steps fills the old value.

## Bound

Staleness is bounded by the TTL when the delete is lost, and by nothing but the race window when the guard is on and every delete arrives.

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
