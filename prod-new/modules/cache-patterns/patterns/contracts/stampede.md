# Stampede protection

Many callers missing one key must not all load it. Three layers, each with its own contract: single-flight inside a process, a lease across processes, and probabilistic early refresh so the miss rarely happens.

Reference subjects: `lease`, `single_flight`, `xfetch`. Vectors: `patterns/vectors/stampede.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

Single-flight (per process, per key):
1. Callers that miss while a load is in flight wait for it and share its result; the origin sees one load.
2. A failed load fails every caller that joined it, once. The flight is then cleared: the next caller starts a new load. A cleared-too-late flight makes the failure sticky.

Lease (across processes), the SET-if-absent-with-expiry form:
3. The lease is taken with a TTL (`lease_ms`). Without one a dead holder blocks the key for good.
4. The lease is never released by the holder: a safe release needs compare-and-delete, which the cache modules' application role does not get. It expires, and a filled key hides it.
5. A loser polls the cache for at most `max_wait_ms` of injected time, then loads for itself (fail open). A bounded wait, never an error and never an unbounded wait.

Early refresh (XFetch form):
6. A hit refreshes early when now - delta * beta * ln(u) >= expiry, with delta the measured cost of one load stored beside the value, beta a scale, u in (0, 1]. The sign matters: it makes the refresh EARLY.
7. A random draw of 0 is clamped, never passed to the logarithm.
8. At most one refresher per key per process; callers inside the window are served the cached value. A refresh that fails costs nothing: the cached value is still valid and is returned.

## Failure modes

- No single-flight: N callers, N loads on every expiry.
- Failure kept in the flight: every later caller gets the old error.
- Lease without TTL: the holder dies and the key can never be loaded by anyone else through the lease.
- Unbounded wait for the lease: callers hang behind a slow or dead holder.
- Early-refresh sign flipped: the refresh happens late, after expiry, which is the stampede again.
- Every caller in the window refreshes: the herd moves from the miss to the early window.

## Bound

A lease holder that dies delays others by at most `lease_ms`; a loser waits at most `max_wait_ms`.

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
