# Write-through with versioned values

The write path updates the origin and then puts the new value in the cache, stored together with the origin's version.

Reference subject: `write_through`. Vectors: `patterns/vectors/write_through.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. [wt.a] Order: commit first, cache second. A failed commit leaves the cache untouched.
2. [wt.b] Every cached value carries the version the origin gave it. The put is an atomic compare-and-set: a put of an older version never replaces a newer one. This closes the reader-fill race and two writers whose puts arrive out of order.
3. [wt.c] Reads fill under the version they read, through the same guarded put. A tombstone is a miss for a reader.
4. [wt.d] A put that fails after a successful commit does not fail the write. The repair writes a TOMBSTONE, an entry with the write's version and no value: it hides the old value from readers and still refuses an older fill that arrives after the repair. If the tombstone cannot be written either, the TTL is the bound.
5. [wt.e] The guard compares only against a PRESENT entry. It holds across the repair (the tombstone), but not once the entry or the tombstone is gone: an EXPIRY or an EVICTION lets an older fill win (vector `write_through.evicted-tombstone-lets-an-older-fill-win`), and the older value is then served for at most the TTL. A reader that loads faster than the TTL avoids the expiry case only; nothing in the client avoids an eviction. Size the cache so entries are not evicted within their lifetime, or accept the TTL bound.

## Store requirements

Rules 2 and 4 need an atomic compare of the stored version with the new one.
- memcached: `cas` fails on a MISSING key, so one command does not cover both cases. Fill a present entry with `gets` (value and CAS token), compare the versions, then `cas` with the token; a lost race fails the `cas`, so reload and compare again. Fill an absent key with `add`, which stores only when nothing is there; if the `add` fails because another client created the key meanwhile, go back to `gets`. Meta commands with a CAS token give the same steps.
- Redis / Valkey: a server-side script, or WATCH / MULTI / EXEC around the key. cache-redis provides `put_if_newer`: a function the application role may call by name; the entry is a hash of version and value, a lower version is refused, an equal or higher one replaces it, and `tombstone` mode stores the version alone. Versions are canonical decimal strings, compared exactly at any size. Proven on the pinned server by cache-redis's `cache-guards-live.sh` (older refused, 9 vs 10, past 2^53, tombstones, 2000 concurrent puts). The guard holds only while the entry exists: a DELETE, expiry or eviction forgets the version (TTL bound only).
- Without it configure `guard: none`: an older reader's put can overwrite the newer value, which is then served for at most the TTL (vector `write_through.unguarded-put-bound-is-the-ttl`).

## Failure modes

- Cache before commit: a commit that then fails leaves an uncommitted value being served.
- Unguarded put: a slow reader holding version 1 overwrites the version 2 a writer cached.
- Set failure ignored: the previous value stays and is served although the origin has moved on.
- Repair by plain delete: an older fill arriving after the delete wins; the tombstone prevents it.

## Bound

Guard on: a write is visible to the next read, unless the guarding entry was lost (both the put and the tombstone failed, or an expiry or eviction removed it): then stale for at most the TTL. Guard off: stale for at most the TTL.

## Vectors

- `write_through.write-populates-cache`: a write commits, then caches the value under its version: the next read is a hit and loads nothing
- `write_through.failed-commit-leaves-cache-untouched`: a write that fails to commit never reaches the cache
- `write_through.older-version-never-replaces-newer`: a slow reader holding version 1 cannot overwrite the version 2 a writer cached meanwhile
- `write_through.cache-set-failure-deletes-the-old-value`: a write whose cache put fails still succeeds, and removes the old cached value so a read cannot serve it
- `write_through.unguarded-put-bound-is-the-ttl`: FAILURE MODE, the specified fallback without an atomic version compare: the older reader's put wins and is served until the TTL
- `write_through.tombstone-blocks-an-older-fill-after-the-repair`: after a failed put the repair leaves a tombstone carrying the version, so an older reader's fill arriving later is still refused
- `write_through.evicted-tombstone-lets-an-older-fill-win`: FAILURE MODE: if the tombstone is evicted before an older reader's fill arrives the guard is gone and the stale value is served for at most the TTL
- `write_through.two-writers-whose-puts-arrive-out-of-order-keep-the-newer`: two writers commit versions 2 and 3 and the older put arrives last: the guarded put refuses it
- `write_through.a-tombstone-is-a-miss-and-the-reader-refills-over-it`: after a failed put left a tombstone a reader loads the origin and refills at the version it read; the next read is a hit
- `write_through.a-failed-repair-leaves-the-old-value-until-the-ttl`: if the put and the tombstone both fail the write still succeeds and the old value is served until the TTL
