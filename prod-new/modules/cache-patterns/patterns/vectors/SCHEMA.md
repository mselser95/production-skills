# Vector schema (version 1)

A vector file is `{"schema": 1, "pattern": "<name>", "vectors": [ ... ]}`. Any language can reuse the JSON: write a runner that
builds the world below, plays the steps, builds the observation and matches `expect` against it. `ref/runner.py` is the reference
runner; `ref/runner.py --validate` checks a file against this schema (unknown keys and ops are errors, never ignored).

## A vector

| key | meaning |
|---|---|
| `id` | `<pattern>.<slug>`, unique, the file's pattern is its prefix |
| `title` | the one-line claim the vector pins |
| `subject` | which pattern implementation is under test (a name the implementation registers; the reference's are in `ref/patterns.py` `SUBJECTS`) |
| `config` | the subject's configuration (TTLs in ms, bounds, flags); documented in the pattern's contract |
| `origin` | `{"rows": {key: value}, "load_latency_ms": n}`: the database. A missing key is not found. Values are never `null`. Every row starts at version 1; each commit adds 1 |
| `store` | `{"latency_ms": n}` simulated cost of each store call (default 0) |
| `rng` | the random source: a list of numbers in [0, 1] returned in order and cycled, or `{"sweep": n}` meaning `i/n` for i in 0..n-1 |
| `steps` | the script, below |
| `expect` | what must hold at the end, below |
| `expect_config_error` | true when constructing the subject must be refused; such a vector has no steps |
| `demonstrates` | `"failure-mode"` marks a vector that records a KNOWN-BAD behaviour on purpose |

Time is a counter in milliseconds that starts at 0 and moves only by `tick`, by `store.latency_ms`, by `origin.load_latency_ms`, by a
`slow` fault, and by a subject's own simulated waits (a lease poll). There is no sleep op and no wall clock: a vector that needed a
real sleep is invalid.

## Steps

| op | fields | does |
|---|---|---|
| `tick` | `ms` | advance the clock, then let the subject run time-driven work (a write-behind flush) |
| `get` | `key`, `node`?, `as`? | one caller reads to completion; `as` records its result |
| `write` | `key`, `value`, `node`?, `as`? | one caller writes to completion |
| `fault` | `target` store/origin/bus, `on` (an operation: get, set, delete, set_nx, load, commit, deliver), `mode` fail/drop/slow, `times`?, `ms`? | arm a fault for the next `times` (default 1) matching calls. `fail` raises, `drop` pretends it worked (a lost delete, a lost bus message), `slow` advances the clock by `ms` |
| `interleave` | `tasks` {name: {do get/write, key, value?, node?}}, `order` [names], `abandon`? [names] | start the named callers and advance them one POINT at a time in `order`; then close the `abandon`ed ones (a crash); then run the rest to completion in declaration order |
| `herd` | `key`, `callers`, `nodes`?, `as` | `callers` simultaneous reads, advanced one POINT each per round in turn, caller i on `nodes[i % len]` |
| `drain` | | run the subject's background work (revalidations) |
| `flush` | | force the subject's queue to flush |
| `crash` | `node`? | the process loses its in-memory state (queue, local cache, in-flight loads) |
| `fill_many` | `count`, `prefix`, `value` | `count` fills `<prefix>0..` through the subject's normal TTL rule |

`node` defaults to `n0`. A POINT is a place a subject's contract names where another caller may run (for example, after a reader
has read the origin and before it fills the cache). Between two POINTs everything is atomic. The POINTs of each subject are the
`# POINT` comments in `ref/patterns.py` and the numbered rules of its contract.

## Result of a read or write

`{"value": <v or null>, "source": <string>, "error": <null or "origin" / "queue_full" / ...>, "waited_ms": n}`. Sources used:
`hit`, `origin`, `origin-notfound`, `origin-uncached`, `origin-after-wait`, `waited`, `joined`, `refreshed`, `negative`, `l1`, `l2`,
`stale-while-revalidate`, `stale-if-error`, `committed`, `queued`, `rejected`, `error`.

## Observation and `expect`

`expect` is a subset of the observation `{results, herd, calls, store, origin, metrics, elapsed_ms}`:

- `results`: `{label: result}` for every step or task with an `as` label (a task is labelled by its name).
- `herd`: `{label: {count, errors, values (the JSON text of each distinct value, sorted), sources {source: n}}}`.
- `calls`: `origin_load, origin_commit, store_get, store_set, store_delete, store_set_nx`, each a count (0 when never called).
- `store`: every live key as `{value, ttl_ms}` (`ttl_ms` null for no expiry). Expecting `null` means the key is absent.
- `origin`: the rows; `null` means absent.
- `metrics`: the subject's counters and gauges (named in its contract); an absent counter is `null`.
- Matching: an object matches as a subset (extra keys in the observation are ignored); a scalar or list must be equal; an object
  whose keys are all among `eq, ne, ge, le, gt, lt` compares a number.
