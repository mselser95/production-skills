# Hot-key and big-value guards

Two limits a service puts around the cache: spread the reads of a known hot key over several copies, and refuse to cache a value above a size cap.

Reference subject: `guards`. Vectors: `patterns/vectors/guards.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. Hot-key replicas: a key declared hot is stored as `key#0 .. key#N-1`. A read picks a replica with the injected random source; each replica fills independently (N loads, once). The plain key is not used.
2. A write to a hot key deletes the plain key AND every replica after the commit. A partial delete serves old values from the replicas it missed.
3. Value cap: a value larger than `max_value_bytes` (UTF-8 bytes) is returned to the caller and NOT stored; that is not an error. A value of exactly the cap is stored.
4. A key not declared hot behaves exactly as without the guard.
Detecting hot keys (a counter per key with a threshold) is a policy a service adds; this contract takes the hot set as configuration.

## Failure modes

- Replica not deleted: a stale copy is served by the replica a write missed.
- Cap off by one, or no cap: either a value at the limit is refused, or one huge value evicts a large share of the cache.
- Hot key left on one copy: one cache node carries the key's whole load.

## Bound

As the aside contract for the plain key; a replica written before a delete is gone after it.

## Vectors

- `guards.big-value-is-served-but-never-cached`: a value over the cap is returned to the caller, not stored, and is not an error
- `guards.value-at-the-cap-is-cached`: the cap is inclusive: a value of exactly max_value_bytes is cached
- `guards.hot-key-reads-spread-over-the-replicas`: reads of a hot key land on four replica keys, each filled on its own, and never on the plain key
- `guards.write-deletes-every-replica`: a write to a hot key deletes all its replicas: no replica serves the old value afterwards
- `guards.cold-key-uses-the-plain-key`: a key not declared hot is stored under its own name
