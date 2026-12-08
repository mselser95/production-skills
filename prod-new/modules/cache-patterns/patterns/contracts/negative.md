# Negative caching

A row that does not exist is remembered, so repeated lookups of a missing key do not reach the origin.

Reference subject: `negative`. Vectors: `patterns/vectors/negative.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. Absence is stored as a distinct marker, never as an empty value that could be mistaken for data.
2. The marker has its OWN, short TTL (`neg_ttl_ms`), separate from the positive TTL. A found row keeps the positive TTL.
3. Creating the row deletes the key and voids the lease, and markers are filled under the same lease as cache-aside: a marker computed before the create is refused, so the new row is visible at once. A reader that is told the lease is held loads and serves, and does not fill. Where the store cannot guard (`guard: none`), a reader that loaded before the create can store its marker after the delete: the row is then invisible for at most `neg_ttl_ms`.
4. An origin error is not "not found": it is never stored as absence. A store error is neither a hit nor an absence: the origin answers and, with no lease, nothing is written.
5. Bound the key space that can create markers (unauthenticated input must not be able to fill the cache with markers). The reference does not enforce this; the hot-key and big-value guard contract is the place a service adds its limits.
6. Not modelled: a read from a lagging replica must not be cached as absence either. The origin here is one consistent source.

## Store requirements

Rule 3 needs the same atomic lease-guarded fill as cache-aside (see that contract's "Store requirements"): memcached meta commands with a CAS token, or `gets` / `cas` with `add`; Redis a script or WATCH / MULTI. cache-redis as shipped cannot do this: grant the application role WATCH/MULTI or a reviewed script, otherwise the race is bounded only by the TTL. (Its README offers `SET NX PX` as a lock; that is the stampede lock, not this guard.)
Without it configure `guard: none`: the row can be hidden for at most `neg_ttl_ms` (vector `negative.unguarded-marker-bound-is-the-negative-ttl`).

## Failure modes

- Marker with the positive TTL: a row created later stays invisible for the whole positive TTL.
- Create without invalidation: the same, until the marker expires.
- Error cached as absence: an outage of the origin becomes "this row does not exist" for the negative TTL.

## Bound

Guarded: a row created behind the cache's back is invisible for at most `neg_ttl_ms`, and a create made through the write path is visible at once. Unguarded: a create racing a marker write hides the row for at most `neg_ttl_ms`.

## Vectors

- `negative.notfound-is-cached-under-its-own-ttl`: a missing row is remembered with a marker and the short negative TTL, not the positive one
- `negative.negative-entry-expires-at-the-short-ttl`: one millisecond before the negative TTL the marker answers; at the TTL the origin is asked again
- `negative.create-clears-the-marker`: creating the row deletes the negative marker, so the new row is visible at once
- `negative.origin-error-is-not-not-found`: a failed load is never cached as 'does not exist': the next read finds the row
- `negative.positive-entries-keep-the-long-ttl`: a found row is cached under the positive TTL
- `negative.create-racing-a-marker-write-is-refused`: a reader that found the row missing before a create cannot store its marker after it: the lease the create voided refuses the fill
- `negative.unguarded-marker-bound-is-the-negative-ttl`: FAILURE MODE, the specified fallback when the store has no guarded fill: the row is invisible for at most neg_ttl_ms
- `negative.store-error-is-never-cached-as-absence`: a failing store read is not a hit and not an absence: the origin answers and nothing is written
- `negative.store-error-on-a-missing-row-writes-no-marker`: when the store read fails and the row is really missing, no marker is written without a lease
