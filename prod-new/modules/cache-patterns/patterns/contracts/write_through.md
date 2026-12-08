# Write-through with versioned values

The write path updates the origin and then puts the new value in the cache, stored together with the origin's version.

Reference subject: `write_through`. Vectors: `patterns/vectors/write_through.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. Order: commit first, cache second. A failed commit leaves the cache untouched.
2. Every cached value carries the version the origin gave it. A put of an older version never replaces a newer one: this closes both the reader-fill race and two writers whose cache puts arrive out of order.
3. A cache put that fails after a successful commit does not fail the write. The old cached value is deleted so it cannot be served; if that delete also fails, the TTL is the bound.
4. Reads fill under the version they read, through the same guarded put.

## Failure modes

- Cache before commit: a commit that then fails leaves an uncommitted value being served.
- Unguarded put: a slow reader holding version 1 overwrites the version 2 a writer cached.
- Set failure ignored: the previous value stays and is served although the origin has moved on.

## Bound

Bounded by the TTL if both the put and the repair delete fail; otherwise a write is visible to the next read.

## Vectors

- `write_through.write-populates-cache`: a write commits, then caches the value under its version: the next read is a hit and loads nothing
- `write_through.failed-commit-leaves-cache-untouched`: a write that fails to commit never reaches the cache
- `write_through.older-version-never-replaces-newer`: a slow reader holding version 1 cannot overwrite the version 2 a writer cached meanwhile
- `write_through.cache-set-failure-deletes-the-old-value`: a write whose cache put fails still succeeds, and removes the old cached value so a read cannot serve it
