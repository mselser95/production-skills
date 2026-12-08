# Read-through

The cache layer owns the loader. Callers ask the layer, which looks in the store and on a miss calls the loader and stores the result.

Reference subject: `read_through`. Vectors: `patterns/vectors/read_through.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. [rt.a] The loader runs only on a miss, and its result is stored under the TTL.
2. [rt.b] A loader error propagates to the caller and is NEVER stored. The next call tries the loader again.
3. [rt.c] A row that does not exist is returned as not found and is not stored by this pattern; remembering absence is the negative-caching contract, with its own TTL and marker.
4. [rt.d] Fail open: a store that fails on read or on write still yields the loader's value.
5. [rt.e] The fill is UNGUARDED: a plain set after the load. A write path that deletes the key (commit, then delete, as in the aside contract) can race a reader's fill, and the reader's older value then stays for at most the TTL (vector `read_through.unguarded-fill-race-bound-is-the-ttl`). Where that bound is too loose, use the cache-aside contract with its lease: this pattern does not offer the guard.

## Failure modes

- Caching the failure: the error (or a marker for it) is stored, and every caller gets it until the TTL ends.
- Cache outage turns into read outage: the store error is returned to the caller instead of falling back to the loader.
- Unguarded fill racing a delete: stale for at most the TTL.

## Bound

A read is as fresh as its entry: at most the TTL stale after any write, because the fill that follows a delete can be an older value.

## Vectors

- `read_through.loads-once-then-hits`: the cache layer loads on a miss and serves the next read from the store
- `read_through.loader-error-propagates-and-is-not-cached`: a failed load is an error to the caller, stores nothing, and the next read tries again
- `read_through.cache-outage-fails-open`: a store that fails on read and on write still yields the origin's value
- `read_through.notfound-is-not-cached-here`: plain read-through stores nothing for a missing row (negative caching is its own pattern)
- `read_through.unguarded-fill-race-bound-is-the-ttl`: FAILURE MODE, stated bound: the read-through fill has no guard, so a reader that loaded before a write can refill the key after the delete and is served stale for at most the TTL (use the cache-aside lease where that is not enough)
