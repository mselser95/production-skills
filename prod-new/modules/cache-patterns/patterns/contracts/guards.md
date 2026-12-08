# Hot-key and big-value guards

Two limits a service puts around the cache: spread the reads of a known hot key over several copies, and refuse to cache a value above a size cap.

Reference subject: `guards`. Vectors: `patterns/vectors/guards.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. [gd.a] Hot-key replicas: a key declared hot is stored as `key#0 .. key#N-1`. A read picks a replica with the injected random source; each replica fills independently (N loads, once). The plain key is not used.
2. [gd.b] Each replica is filled under its own lease, the cache-aside guard applied per replica key: a reader that loaded before a write cannot refill a replica after the write deleted it, and a reader told the lease is held serves without filling.
3. [gd.c] A write to a hot key deletes the plain key AND every replica after the commit. A partial delete serves old values from the replicas it missed, and a delete the store loses leaves that replica stale for at most `ttl_ms`.
4. [gd.d] Value cap: a value larger than `max_value_bytes` (UTF-8 bytes) is returned to the caller and NOT stored; that is not an error. A value of exactly the cap is stored.
5. [gd.e] A key not declared hot behaves exactly as without the guard.
Detecting hot keys (a counter per key with a threshold) is a policy a service adds; this contract takes the hot set as configuration.

## Store requirements

Rule 2 needs the same atomic lease-guarded fill as cache-aside (see that contract's "Store requirements"): memcached meta commands with a CAS token, or `gets` / `cas` with `add`; Redis a script or WATCH / MULTI. cache-redis provides `fill_if_lease`, called once per replica key under that replica's own lease. Replica keys and their leases are in one slot only if they share a hash tag, and a single delete of every replica spans slots on a cluster (cluster mode is not run): there a write deletes replica by replica, and a replica a delete missed is stale for at most `ttl_ms`.
Without it configure `guard: none`. Replica fills are then unguarded: a reader that loaded before a write can refill a replica after the delete, which is then stale for at most `ttl_ms` (vector `guards.unguarded-replica-fill-bound-is-the-ttl`).

## Failure modes

- Replica not deleted: a stale copy is served by the replica a write missed (until `ttl_ms` if the delete was lost, for good if the code skips it).
- Unguarded replica fill: the stale-set race of cache-aside, once per replica.
- Cap off by one, or no cap: either a value at the limit is refused, or one huge value evicts a large share of the cache.
- Hot key left on one copy: one cache node carries the key's whole load.

## Bound

Guarded: a replica never serves a value older than the last write once the write's deletes arrived; a lost delete, or `guard: none` with a racing reader: stale for at most `ttl_ms` per replica.

## Vectors

- `guards.big-value-is-served-but-never-cached`: a value over the cap is returned to the caller, not stored, and is not an error
- `guards.value-at-the-cap-is-cached`: the cap is inclusive: a value of exactly max_value_bytes is cached
- `guards.hot-key-reads-spread-over-the-replicas`: reads of a hot key land on four replica keys, each filled on its own, and never on the plain key
- `guards.write-deletes-every-replica`: a write to a hot key deletes all its replicas: no replica serves the old value afterwards
- `guards.cold-key-uses-the-plain-key`: a key not declared hot is stored under its own name
- `guards.stale-replica-fill-is-refused-by-the-lease`: a reader that loaded a hot key before a write cannot refill its replica after the write deleted it
- `guards.reader-told-the-lease-is-held-serves-without-filling`: a reader that misses a hot replica while another holds its lease is served from the origin and does not fill the replica
- `guards.unguarded-replica-fill-bound-is-the-ttl`: FAILURE MODE, the specified fallback without a guarded fill: a reader that loaded before a write refills a replica after the delete, stale for at most ttl_ms
- `guards.undeleted-replica-is-stale-for-at-most-the-ttl`: a write whose deletes of the plain key and replica 0 are lost leaves that replica serving the old value for at most ttl_ms
