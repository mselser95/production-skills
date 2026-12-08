# Negative caching

A row that does not exist is remembered, so repeated lookups of a missing key do not reach the origin.

Reference subject: `negative`. Vectors: `patterns/vectors/negative.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. Absence is stored as a distinct marker, never as an empty value that could be mistaken for data.
2. The marker has its OWN, short TTL (`neg_ttl_ms`), separate from the positive TTL. A found row keeps the positive TTL.
3. Creating the row (any write) deletes the key, so the new row is visible at once, not after the negative TTL.
4. An origin error is not "not found": it is never stored as absence.
5. Bound the key space that can create markers (unauthenticated input must not be able to fill the cache with markers). The reference does not enforce this; the hot-key and big-value guard contract is the place a service adds its limits.

## Failure modes

- Marker with the positive TTL: a row created later stays invisible for the whole positive TTL.
- Create without invalidation: the same, until the marker expires.
- Error cached as absence: an outage of the origin becomes "this row does not exist" for the negative TTL.

## Bound

A row created behind the cache's back is invisible for at most `neg_ttl_ms`.

## Vectors

- `negative.notfound-is-cached-under-its-own-ttl`: a missing row is remembered with a marker and the short negative TTL, not the positive one
- `negative.negative-entry-expires-at-the-short-ttl`: one millisecond before the negative TTL the marker answers; at the TTL the origin is asked again
- `negative.create-clears-the-marker`: creating the row deletes the negative marker, so the new row is visible at once
- `negative.origin-error-is-not-not-found`: a failed load is never cached as 'does not exist': the next read finds the row
- `negative.positive-entries-keep-the-long-ttl`: a found row is cached under the positive TTL
