# Stale-while-revalidate and stale-if-error

An entry has three ages. Fresh: served as is. Stale within `swr_ms`: served at once while one revalidation runs in the background. Past that, a synchronous load; if the origin fails, the stale value is still served while the entry is younger than `sie_ms` past its freshness.

Reference subject: `swr`. Vectors: `patterns/vectors/swr.json`. Reading the vectors: `patterns/vectors/SCHEMA.md`.

## Contract

1. [sw.a] Fresh entries never touch the origin.
2. [sw.b] A stale read inside the swr window returns the stale value immediately, marked, and queues ONE revalidation per key per process, however many readers arrive. This holds during an origin outage too: the stale read does not ask the origin.
3. [sw.c] The stale read itself performs no origin call; the revalidation runs in the background (the reference's `drain`).
4. [sw.d] A failed revalidation leaves the entry as it is: it does not delete it and does not extend its window.
5. [sw.e] Past the swr window the load is synchronous, and the caller is not served stale unless the load fails.
6. [sw.f] Stale-if-error is a bound the code enforces: past fresh + sie_ms the stale value is not served by the error path, even though the store still holds it (retention is longer than the bound on purpose). The error surfaces.
7. [sw.g] With nothing cached and the origin down there is nothing to serve: an error.
8. [sw.h] A successful revalidation stores the new value as a fresh entry (the fresh window starts when it completes), so the read after it is a plain hit; a stale entry is not left stale by a revalidation that worked.

## Failure modes

- Stale served past its bound: an outage turns into arbitrarily old data.
- Revalidation not deduplicated: every stale reader loads, which is the stampede inside the swr window.
- Blocking on revalidation: the stale window gives no latency benefit.

## Bound

Served age is at most fresh + max(swr_ms, sie_ms): inside the swr window stale is served without asking the origin, and the sie window extends it only when sie_ms is the larger. Set sie_ms at least swr_ms if the outage bound is meant to be sie_ms.

## Vectors

- `swr.fresh-entry-is-served-without-the-origin`: inside the fresh window the entry is a plain hit
- `swr.stale-entry-is-served-at-once-and-revalidated-once`: past the fresh window every caller is served the stale value and ONE revalidation is queued
- `swr.no-load-happens-before-the-drain`: the stale read itself never touches the origin
- `swr.after-the-drain-the-entry-is-fresh-again`: a completed revalidation makes the next read a hit
- `swr.beyond-the-window-the-load-is-synchronous`: past fresh + swr the caller waits for a load instead of being served stale
- `swr.stale-if-error-serves-within-the-bound`: when the origin fails inside fresh + sie the stale value is served and marked
- `swr.stale-if-error-never-serves-past-its-bound`: at fresh + sie the stale value is no longer served although the store still holds it: the error surfaces
- `swr.revalidation-failure-keeps-the-entry`: a failed revalidation leaves the entry untouched
- `swr.miss-with-origin-down-is-an-error`: with nothing cached and the origin down there is nothing to serve
- `swr.outage-inside-a-longer-swr-window-serves-up-to-the-swr-bound`: when swr_ms exceeds sie_ms an outage still serves stale until fresh + swr_ms, and an error from then on: the bound is the larger window
