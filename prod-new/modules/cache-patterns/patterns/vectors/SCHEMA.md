# Vector schema (version 2)

A vector file is `{"schema": 2, "pattern": "<name>", "vectors": [ ... ]}`. Any language can reuse the JSON: write a runner that
builds the world below (version 2 made `tasks` a list: version 1 relied on the key order of a JSON object), plays the steps, builds the observation and matches `expect` against it. `ref/runner.py` is the reference
runner; `ref/runner.py --validate` checks a file against this schema (unknown keys, ops, expectation keys, call counters and result fields are errors, never ignored; the runner also refuses an unknown or missing `config` key and an expected metric the subject does not report).

## A vector

| key | meaning |
|---|---|
| `id` | `<pattern>.<slug>`, unique, the file's pattern is its prefix |
| `title` | the one-line claim the vector pins |
| `subject` | which pattern implementation is under test (a name the implementation registers; the reference's are in `ref/patterns.py` `SUBJECTS`) |
| `config` | the subject's configuration (TTLs in ms, bounds, flags); documented in the pattern's contract |
| `origin` | `{"rows": {key: value}, "load_latency_ms": n}`: the database. A missing key is not found. Values are never `null`. Every row starts at version 1; each commit adds 1 |
| `store` | `{"latency_ms": n, "lease_ttl_ms": n}`: simulated cost of each store call (default 0) and how long a miss lease lives (default 10000, a fake-store setting) |
| `rng` | the random source: a list of numbers in the CLOSED range [0, 1] returned in order and cycled (a value outside is refused by `--validate`), or `{"sweep": n}` meaning `i/n` for i in 0..n-1 |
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
| `interleave` | `tasks` LIST of {name, do get/write, key, value?, node?}, `order` [names], `abandon`? [names] | start the named callers and advance them one POINT at a time in `order`; then close the `abandon`ed ones (a crash); then run the rest to completion in the order of the `tasks` list |
| `herd` | `key`, `callers`, `nodes`?, `as` | `callers` simultaneous reads, advanced one POINT each per round in turn, caller i on `nodes[i % len]` |
| `drain` | | run the subject's background work (revalidations) |
| `flush` | | force the subject's queue to flush |
| `evict` | `key` | the store drops the entry early (see "Fake store versus real servers") |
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
- `metrics`: the subject's counters and gauges. Every counter the subject declares is reported, 0 when it never fired, so `0` is a real expectation; naming a metric the subject does not report fails the vector (a typo cannot pass as null).
- Matching: an object matches as a subset (extra keys in the observation are ignored); a scalar or list must be equal; an object
  whose keys are all among `eq, ne, ge, le, gt, lt` compares a number.

## The http pattern (`vectors/http.json`)

Same file shape (`{"schema": 2, "pattern": "http", "vectors": [...]}`) and the same subset matching, but a different world, because an HTTP cache is a function of requests and response headers, not of get/write and a store. The runner routes a vector whose `subject` is `http_shared_cache` to `ref/http_cache.py` and validates the file with its own strict key lists (an unknown key, op, expectation field or config key is an error). Schema 2 was NOT bumped: no existing file changed meaning.

| key | meaning |
|---|---|
| `id`, `title`, `subject`, `demonstrates` | as above; `id` is `http.<slug>`, `subject` is `http_shared_cache` |
| `config` | exactly `{"strict_s_maxage": bool, "set_cookie": "never-store" or "store"}`; both required in the file; `strict_s_maxage: true` is the default the contract describes (an `s-maxage` response is never served stale), `false` is the opt-in deviation (see `contracts/http.md` rules 4 and 10) |
| `origin` | `{"resources": {url: resource}}`; a resource is `{status?, headers?, body?, body_by?, unsafe_status?}`: headers are lower case, `body_by` is `{"header": name, "values": {value: body}, "default": body}` (the body depends on one request header), `etag_by` has the same shape and gives each representation its own `ETag`, `unsafe_status` answers a POST/PUT/DELETE/PATCH (default 200). The origin adds `date` (the clock) when the resource sets none, answers `If-None-Match` (against `etag`, which wins) and `If-Modified-Since` (against `last-modified`) with a 304 that carries the resource's headers and no body, and returns 404 for an unknown URL |
| `steps` | `request` {method? (GET default, POST, PUT, DELETE, PATCH), url, headers? (lower-case names), as?}; `tick` {s} advances SECONDS; `origin_set` {url, resource} replaces a resource; `origin_down` {down} makes every origin call a connection failure; `drain` runs the queued stale-while-revalidate validations. Time is whole seconds, `Date`/`Expires`/`Last-Modified` are integers on the same clock |
| `expect` | subset of `{responses, origin, stored, pending}` |

A response is `{status, headers, body, source, age}`: `source` is one of `hit`, `miss` (no stored copy), `origin` (a stored copy was replaced), `revalidated` (a 304), `stale-while-revalidate`, `stale-if-error`, `gateway-timeout` (the origin was unreachable, status 504), `origin-error` (an origin 5xx passed through), `only-if-cached` (504); `age` is the Age the cache reports, null when the body came straight from the origin. `expect.responses` fields: `status, body, source, age, headers` (headers match as a subset). `expect.origin`: `calls`, `conditional` (calls carrying a validator), `bodies_sent` (answers that carried a body: a 304 carries none). `expect.stored`: `{url: number of stored variants}` for every URL the vector mentions. `expect.pending`: queued background validations.

## The materialized_view and in_process patterns

Same file shape (`{"schema": 2, "pattern": "materialized_view" or "in_process", "vectors": [...]}`) and the same subset matching, but each is a script over its own model, not over get/write and a store (like http, and routed the same way: by `subject`, `materialized_view` to `ref/matview.py`, `in_process_cache` to `ref/inproc.py`; `ref/runner.py` holds the strict key lists). Schema 2 was not bumped: no existing file changed meaning. Top-level keys: `id` (`<pattern>.<slug>`), `title`, `subject`, `config`, `origin` (`{"rows": {key: value}}`: the source table, or the loader's rows), `steps`, `expect`, `demonstrates`, `expect_config_error` (the config must be refused; such a vector has no steps and no `expect`). Time is a millisecond counter that only `tick` and a waiting read move. A script that is malformed (an unknown node, an undeclared refresher, two open transactions writing one key) fails the vector as `schema:`.

**materialized_view.** `config`: `mode` (required, `full` or `incremental`), then optional `cursor` (`horizon` default, or `naive`), `exclusion` (`lock` default, `monotonic`, `none`), `view` (`rows` default, or `aggregate` with `aggregate` one of sum, count, min, max, count_distinct), `period_ms` (1000), `duration_ms` (100; must be below the period), `auto_refresh` (false: when true a refresher starts at every multiple of the period and finishes `duration_ms` later, and the manual refresh ops are refused), `wait_fallback` (`source` default, or `error`), `poll_ms` (10). Steps:

| op | fields | does |
|---|---|---|
| `tick` | `ms` | advance the clock; automatic refresh events due on the way run in order |
| `begin` / `commit` / `abort` | `tx`, `writes` {key: value or null (a delete)} / `tx`, `as`? / `tx` | a transaction takes its log position at `begin`; its entry is visible at `commit`; `commit` returns `{position, ts}` |
| `write` | `writes`, `as`? | begin and commit at once |
| `refresh_start` | `r`, `mode`? (override), `as`? | take the snapshot and the work; result `{status: started or skipped}` (`skipped` = the lock is held) |
| `refresh_step` | `r`, `n` | apply `n` work items to the refresher's private copy; nothing is visible yet |
| `refresh_finish` | `r`, `as`? | finish the work and swap; result `{status: ok, failed, or discarded}` |
| `refresh_abandon` | `r` | the refresher dies; its lock is released and nothing is swapped |
| `fail_refresh` | `times`? | the next `times` finishes fail (a source outage) |
| `redeliver` | `ids`, `as`? | a duplicate delivery of those log entries to the live view; result `{rows_changed}` |
| `read` | `key`?, `as`? | `{value, found, error (not-built or null), source, watermark, as_of_ms, age_ms, stale_alert}`; no key for an aggregate |
| `read_wait` | `key`, `position`, `timeout_ms`, `as`? | wait (polling, the clock moves) for the watermark to reach `position`, else fall back; adds `waited_ms`; `source` is `view`, `source` or `error` |

`expect` keys: `results` (by label), `view` (`built`, `watermark`, `as_of_ms`, `agg`, `rows` {key: value} of live rows, `tombstones`), `source` (`rows`, `open` transactions), `metrics` (refreshes_ok, refresh_failures, refresh_skipped, refresh_discarded, consecutive_failures, last_success_ms, last_rows_changed, last_duration_ms, as_of_age_ms, stale_alert, alert_after_ms, source_scans, fallbacks, rows_changed_total).

**in_process.** `config`: `max_entries` (required, at least 1), then optional `max_weight`, `weigher` (`one` default, `length`: the length of a string), `ttl_ms`, `expiry` (`after_write` default, `after_access` which needs `ttl_ms` and `max_age_ms`), `negative_ttl_ms` (needs `max_negative_entries`), `cache_failures` (needs `negative_ttl_ms`), `normalize` (`identity`, `trim_lower`), `max_key_len`, `copy` (`on_read` default, `none`), `fill_fence` (`generation` default, or `none`, which needs `ttl_ms`), `nodes` (default `["n0"]`: several caches that share the origin and nothing else). Steps:

| op | fields | does |
|---|---|---|
| `tick` | `ms` | advance the clock |
| `get` | `key`, `as`, `node`? | a whole read: a miss starts the load and finishes it at once (a load fault applies) |
| `start_get` | `caller`, `key`, `node`? | begin a read; on a miss it becomes the loader (and the loader reads the origin NOW, not when it completes) or joins the load in flight; the caller's result is `{source: pending}` until `complete_load` |
| `complete_load` | `key`, `node`?, `fail`?, `nth`? | a loader for `key` returns (or fails) and answers every caller waiting on it; `nth` picks which load in flight (0, the oldest, default: an invalidation can leave a detached old load beside a new one) |
| `origin_set` | `key`, `value` (null removes) | change the origin row |
| `write` | `key`, `value`, `node`?, `broadcast`?, `between`? | commit the value to the origin, then invalidate the key here (and, with `broadcast`, on the peers); `between` names a caller that starts a read after the commit and before the invalidation |
| `invalidate` | `key`, `node`?, `broadcast`? | drop the key here; with `broadcast`, tell every other node (a message that `fault` can drop) |
| `sweep` | `node`? | remove the expired entries now |
| `fault` | `on` (`load` or `broadcast`), `mode`, `times`? | the next `times` loads fail, or the next broadcasts are lost |
| `mutate_result` | `label`, `set` | the caller changes the object it was given |

A result is `{value, source, error}`; `source` is `hit`, `loaded` (the loader's caller), `joined`, `negative`, `error` or `pending`. `expect` keys: `results` (by `as` or `caller` label) and `nodes` (by node: `keys` sorted, `order` least to most recently used, `size`, `weight`, `negatives`, `inflight` keys, `metrics`: hits, misses, loads, load_failures, joined, rejected, bypassed, negative_hits, evictions_capacity, evictions_expired, evictions_explicit, fill_refused, size, weight, negative_entries, fence_entries).

## Fake store versus real servers

The reference store is a model, not a server. A vector's verdict is about the contract; each difference below is a place a live lane
must confirm the real server before the contract is trusted on it.

- Expiry instant: an entry is live strictly BEFORE its expiry time and gone AT it (`expires_at > now`). Redis and memcached differ by
  one time unit at that instant, so every bound in a contract is "at most the TTL, give or take one unit"; no vector sits on the edge
  except where a contract states the edge (`negative` expires at exactly the TTL).
- TTL resolution: the fake takes milliseconds. memcached takes whole seconds: a client rounds a millisecond TTL UP to the next whole
  second (never shorter than asked, so a bound is never undershot) and states the rounded value in its staleness budget.
- Eviction: none happens by itself; an entry lives until its TTL, a delete or an overwrite. A vector can inject one with the `evict`
  step (or `{"evict": key}` in an interleave `order`), which drops the entry and leaves leases alone. Early loss only turns a hit into
  a miss, which is safe for most contracts, but NOT for those whose guard depends on an entry surviving: write-through (the version
  entry and the tombstone: an evicted one lets an older fill win, vector `write_through.evicted-tombstone-lets-an-older-fill-win`) and
  write-behind (an evicted acknowledged value is re-read from the old row, vector `write_behind.evicted-entry-reads-the-old-row-until-the-ttl`).
- Leases: a miss hands out a token; a second miss while it is live is told "held" and gets no token; a delete, or the lease's expiry,
  voids it; a guarded set is accepted only with the live token. A fault of mode `drop` on a set (plain, guarded or lease-taking)
  makes it return success without storing.
- Atomic compare-and-set (`set_with_lease`, `set_if_held`, `set_if_newer`) is one step in the fake. See each contract's "Store
  requirements" for what a real store must offer.
