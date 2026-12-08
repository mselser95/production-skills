# Stampede protection

Many callers missing one key must not all load it. Three layers, each with its own contract: single-flight inside a process, a lease across processes, and probabilistic early refresh so the miss rarely happens.

Reference subjects: `lease`, `single_flight`, `xfetch`. Vectors: `patterns/vectors/stampede.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

Single-flight (per process, per key):
1. [st.a] Callers that miss while a load is in flight wait for it and share its result; the origin sees one load.
2. [st.b] A failed load fails every caller that joined it, once. The flight is then cleared: the next caller starts a new load. A cleared-too-late flight makes the failure sticky.

Lease (across processes), the SET-if-absent-with-expiry form with a token:
3. [st.c] The lease is taken with a TTL (`lease_ms`) and holds a unique token. Without a TTL a dead holder blocks the key for good.
4. [st.d] The holder is never asked to release it. A write DELETES the key AND the lease, so a reader right after a write takes a fresh lease instead of waiting out the old one.
5. [st.e] A fill is accepted only while the filler's token is still the lease's value; a filler whose lease was voided by a write is refused, so a late setter cannot store a stale value.
6. [st.f] A loser polls the cache for at most `max_wait_ms` of injected time, then loads for itself (fail open). A bounded wait, never an error and never an unbounded wait. If the lease write itself errors, the caller loads directly (fail open).

Early refresh (XFetch form):
7. [st.g] A hit refreshes early when now - delta * beta * ln(u) >= expiry, with delta the measured cost of one load stored beside the value, beta a scale, u in (0, 1]. The sign matters: it makes the refresh EARLY.
8. [st.h] A random draw of 0 is clamped, never passed to the logarithm.
9. [st.i] At most one refresher per key per process; callers inside the window are served the cached value. A refresh that fails costs nothing: the cached value is still valid and is returned.

## Store requirements

Taking the lease needs only SET-if-absent with an expiry (memcached `add`, Redis `SET NX PX`): cache-redis can do it as shipped. Rule 5, filling only while the token is held, compares one key and writes another: a Redis server-side script or WATCH / MULTI. cache-redis provides `fill_if_lease` for it (release flag 0 keeps the lock for its TTL): one call compares the lock key's token and writes the value key. Name the value and the lock with one shared hash tag so they sit in one slot on a cluster (cluster mode itself is not run). Proven on the pinned server by cache-redis's `cache-guards-live.sh` (a late setter with an expired, wrong or voided token is refused).
memcached has no two-key atomic: use the item's own miss lease (the cache-aside contract) there. Without the check the fill is a check-then-set with a narrow window; the TTL is then the bound for a late setter.

## Failure modes

- No single-flight: N callers, N loads on every expiry.
- Failure kept in the flight: every later caller gets the old error.
- Lease without TTL: the holder dies and the key can never be loaded by anyone else through the lease.
- Unbounded wait for the lease: callers hang behind a slow or dead holder.
- Early-refresh sign flipped: the refresh happens late, after expiry, which is the stampede again.
- Every caller in the window refreshes: the herd moves from the miss to the early window.
- Lease never voided by a write: a reader right after a write waits `max_wait_ms` behind a holder whose answer is now stale.
- Fill without the token check: a holder that loaded before a write stores its stale value after it.

## Bound

A lease holder that dies delays others by at most `lease_ms`; a loser waits at most `max_wait_ms`; a stale late setter is refused while the store can check the token, else stale for at most the TTL. A loser that waited out the cap fills with no token to check, so a write between its load and its fill leaves its value for at most the TTL (vector `stampede.late-setter-after-the-wait-cap-is-bounded-by-the-ttl`).

## Vectors

- `stampede.single-flight-collapses-a-herd-to-one-load`: 100 concurrent callers on one cold key cause one origin load and all receive its value
- `stampede.single-flight-then-hits`: after the herd the key is a hit: no second load
- `stampede.single-flight-failure-is-shared-but-not-sticky`: a failed load fails every joined caller once; the next caller starts a fresh load
- `stampede.lease-lets-one-process-load`: of two processes missing the same key one takes the lease and loads; the other polls and receives the filled value
- `stampede.lease-has-a-ttl-so-a-dead-winner-cannot-block`: when the lease holder dies, the lease expires on its own and the next caller loads at once
- `stampede.lease-loser-fails-open-after-the-cap`: a caller that waits max_wait_ms for a live lease holder loads for itself instead of failing
- `stampede.xfetch-does-not-refresh-far-from-expiry`: with delta 1000 ms and u=0.1 the early window is about 2303 ms: 2400 ms before expiry is a plain hit
- `stampede.xfetch-refreshes-early-near-expiry`: 2300 ms before expiry the same entry is inside the early window and is refreshed
- `stampede.xfetch-only-one-refresher-in-a-herd`: 10 callers inside the early window cause one refresh; the others are served the cached value
- `stampede.xfetch-rand-zero-is-clamped`: a random draw of exactly 0 must not break the logarithm: it means refresh now
- `stampede.xfetch-failed-refresh-serves-the-cached-value`: a refresh that fails costs nothing: the still-valid cached value is returned
- `stampede.write-voids-the-lease`: a write deletes the lease with the key: a reader right after it takes the lease and loads at once instead of waiting out the old holder's lease
- `stampede.late-setter-with-a-voided-lease-is-refused`: a holder that loaded before a write cannot fill after it: its lease token was voided by the write
- `stampede.lease-fails-open-when-the-lease-service-errors`: if the lease write itself fails the caller loads directly instead of failing or waiting
- `stampede.late-setter-after-the-wait-cap-is-bounded-by-the-ttl`: FAILURE MODE, stated bound: a loser that waited out the cap loads and fills with no lease to check, so a write between its load and its fill leaves its value for at most the TTL
