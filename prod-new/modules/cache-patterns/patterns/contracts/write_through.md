# Write-through with versioned values

The write path updates the origin and then puts the new value in the cache, stored together with the origin's version.

Reference subject: `write_through`. Vectors: `patterns/vectors/write_through.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. Order: commit first, cache second. A failed commit leaves the cache untouched.
2. Every cached value carries the version the origin gave it. The put is an atomic compare-and-set: a put of an older version never replaces a newer one. This closes the reader-fill race and two writers whose puts arrive out of order.
3. Reads fill under the version they read, through the same guarded put. A tombstone is a miss for a reader.
4. A put that fails after a successful commit does not fail the write. The repair writes a TOMBSTONE, an entry with the write's version and no value: it hides the old value from readers and still refuses an older fill that arrives after the repair. If the tombstone cannot be written either, the TTL is the bound.
5. The guard compares only against a present entry. It holds across the repair (the tombstone) and across a lost entry only while the entry lives: after an expiry a reader whose load-to-fill time exceeds the TTL can still win. Keep a reader's load shorter than the TTL.

## Store requirements

Rules 2 and 4 need an atomic compare of the stored version with the new one.
- memcached: a `gets` / `cas` loop on the envelope (read it, compare versions, `cas` with the token; retry on a lost race), or meta commands with a CAS token.
- Redis / Valkey: a server-side script, or WATCH / MULTI / EXEC around the key. cache-redis as shipped cannot do this: grant the application role WATCH/MULTI or a reviewed script, otherwise the race is bounded only by the TTL. (Its README offers `SET NX PX` as a lock; that is the stampede lock, not this guard.)
- Without it configure `guard: none`: an older reader's put can overwrite the newer value, which is then served for at most the TTL (vector `write_through.unguarded-put-bound-is-the-ttl`).

## Failure modes

- Cache before commit: a commit that then fails leaves an uncommitted value being served.
- Unguarded put: a slow reader holding version 1 overwrites the version 2 a writer cached.
- Set failure ignored: the previous value stays and is served although the origin has moved on.
- Repair by plain delete: an older fill arriving after the delete wins; the tombstone prevents it.

## Bound

Guard on: a write is visible to the next read; if both the put and the tombstone fail, or a reader outlives the TTL, stale for at most the TTL. Guard off: stale for at most the TTL.

## Vectors

- `write_through.write-populates-cache`: a write commits, then caches the value under its version: the next read is a hit and loads nothing
- `write_through.failed-commit-leaves-cache-untouched`: a write that fails to commit never reaches the cache
- `write_through.older-version-never-replaces-newer`: a slow reader holding version 1 cannot overwrite the version 2 a writer cached meanwhile
- `write_through.cache-set-failure-deletes-the-old-value`: a write whose cache put fails still succeeds, and removes the old cached value so a read cannot serve it
- `write_through.unguarded-put-bound-is-the-ttl`: FAILURE MODE, the specified fallback without an atomic version compare: the older reader's put wins and is served until the TTL
- `write_through.tombstone-blocks-an-older-fill-after-the-repair`: after a failed put the repair leaves a tombstone carrying the version, so an older reader's fill arriving later is still refused
