# cache-patterns: the cache patterns as contracts, vectors and a runnable reference

The cache modules (`cache-redis`, `cache-memcached`) ship a server and its configuration. This module ships what a SERVICE does
with that server: thirteen patterns, each as a short contract (invariants, failure modes, the bound it gives), language-neutral test
vectors, and one reference implementation in Python (standard library only) that the vectors run against. A wrong sentence about
a pattern now fails a test instead of staying green. It is a library with no runtime unit: `unit_kind` is `none`, nothing is
deployed, and the files are placed at `patterns/` and `scripts/` of the repository that adopts it.

| pattern | contract | vectors | decision card it makes executable |
|---|---|---|---|
| cache-aside with delete-on-write, stale-set race | `contracts/aside.md` | 14 | cache-aside-and-invalidation |
| read-through | `contracts/read_through.md` | 5 | cache-aside-and-invalidation |
| write-through, versioned values | `contracts/write_through.md` | 10 | write-path-cache-pattern-choice |
| write-behind, bounded queue, loss window | `contracts/write_behind.md` | 11 | write-path-cache-pattern-choice |
| TTL with jitter | `contracts/ttl_jitter.md` | 11 | ttl-budget-and-jitter |
| stampede: single-flight, lease, early refresh | `contracts/stampede.md` | 15 | stampede-protection-choice |
| stale-while-revalidate, stale-if-error | `contracts/swr.md` | 10 | stale-while-revalidate-and-origin-shield |
| negative caching | `contracts/negative.md` | 11 | negative-caching-and-poisoning |
| two tiers, L1 and L2, invalidation fan-out | `contracts/two_tier.md` | 13 | two-tier-process-and-shared-cache |
| hot-key replicas, big-value cap | `contracts/guards.md` | 9 | hot-key-and-skew-mitigation |
| HTTP caching in a shared cache (proxy, CDN): storing, Vary, validation, Age, stale windows | `contracts/http.md` | 62 | edge-cache-keys-and-ttl-policy, conditional-requests-and-targeted-purge |
| materialized / precomputed view as a cache: refresh bound, atomic swap, change-log horizon, idempotent apply, read-your-writes wait, aggregates (claims `mv.a` to `mv.h`) | `contracts/materialized_view.md` | 27 | (no card yet) |
| in-process cache: bounds and eviction, expiry, single-flight, per-process copies, mutation safety, key cardinality, metrics (claims `ip.a` to `ip.h`, the last is the fill fence against an invalidation during a load) | `contracts/in_process.md` | 37 | two-tier-process-and-shared-cache (the L1 half) |

`patterns/patterns.tsv` is the index (pattern, contract, vectors, reference subjects); the static check keeps the three in step.

## How a service consumes it

1. Read the contract of the pattern you use and put its numbered rules in your design note. The `Bound` section is the number
   your staleness budget or loss window must include.
2. Take `patterns/vectors/*.json` and write a runner for your language from `patterns/vectors/SCHEMA.md` (about 150 lines: a
   clock that only `tick` moves, a fake store, a fake origin, the ops, the subset match). Adapt YOUR cache layer to the subject
   interface (`get`, `write`, and the few background hooks) and run every vector of the patterns you use in your CI. A vector is
   the claim, so a failing vector is a bug in your layer, not in the vector.
3. Keep your layer's own mutation tests: break the guarded behaviour (skip the delete, drop the TTL, flip the early-refresh
   sign), require the named vector to go red. `patterns/tests/mutants.py` is the list to copy: each row names the vector that
   must catch it.
4. The reference (`patterns/ref/`) is the oracle for what a vector means when SCHEMA.md is ambiguous. It is not a library to
   ship: it has a fake store and a scripted clock, no network and no threads. Concurrency is modelled by `# POINT` markers: a
   caller yields where the contract lets another caller run, and `interleave` scripts the order.

## Run it

```
python3 -I -B patterns/ref/runner.py                 # every vector on the reference; "N ok, M failed"
python3 -I -B patterns/ref/runner.py --only '^aside' # a subset by id regex
python3 -I -B patterns/tests/test_patterns.py        # vectors + mutants + honest variants (483 tests)
python3 -I -B scripts/http_cache_lint.py --routes patterns/http/routes.cache.json --samples patterns/http/headers.sample.json
                                                     # the header lint over the example; "http-cache-lint: FINDINGS 0"
bash scripts/patterns-check.sh                       # the static check: ends "patterns-check: FAIL 0"
bash scripts/tests/patterns-selftest.sh              # proves the check can fail; "N ok, M failed"
```
Measured on the CI image (Python 3.14.4, GNU bash 5.3): the vector run and the unit tests take under a second each; the selftest a few seconds.

## What is proven, and how

- Every vector passes on the reference (one test per vector).
- 202 mutants of the reference (patterns, the fake store, the http, view and in-process models), one edit each, run after a green control copy; each must turn its NAMED vector red BY A FAILED EXPECTATION (a mutant that is red only because it crashes must be listed in `CRASH_EXPECTED`: 2 are, `xfetch-no-clamp` and `lease-wait-unbounded`), and the edit must
  apply exactly once. 15 honest variants (same behaviour, different code) must leave every vector green.
- The runner is strict: an unknown config key, op, expectation key, metric, call counter or result field fails the vector, and `tasks` of an interleave is a list (schema 2).
- The selftest also assembles the module alone with the repo's assembler and runs the assembled copy's check AND its selftest (CI assembles it nowhere else); a case that cannot run in an environment is reported as skipped, never as ok.
- The HTTP pattern is its own vector shape (`vectors/SCHEMA.md`, "The http pattern") run on `ref/http_cache.py`; every rule of the contract has a vector for the adversarial case, and 48 of the 202 mutants edit that simulator. The HTTP contract's default is strict `s-maxage` (config `strict_s_maxage: true`: an `s-maxage` response is never served stale, not inside a stale window either); `strict_s_maxage: false` is the named opt-in deviation for a CDN documented to honour the windows, and has its own vector. `scripts/http_cache_lint.py` reports contradictions between a service's declared route policy and the headers it emits (12 rules and 3 notes; it refuses a duplicate JSON key, reads list-valued headers and mixed-case names, and does not take a field-qualified `private="x"` for protection; a control and a RED mutation per rule in the selftest, honest header sets that must stay clean).
- The two newest patterns are scripts over their own model (`ref/matview.py`, `ref/inproc.py`; the vector shape is in `vectors/SCHEMA.md`, "The materialized_view and in_process patterns"). Neither contract names a cache-redis function: the in-process one says `process memory; no store`, the view's one states what Postgres provides and what a hand-kept summary table must add, each statement labelled as documentation knowledge not run here, and the CONTRACT rule requires exactly that.
- Not modelled, by contract (the CLAIMS rule ties this list to the `## Not modelled` and `## Not proven` headings: the item count of each contract must equal the number below, so an item added under either heading without a line here is red):
  - not modelled, `negative`: 2 items (the key-space bound for markers; a read from a lagging replica)
  - not modelled, `in_process`: 3 items (expiry or eviction of a key's own entry during its load; origin read-your-writes; the fence across processes and origins)
- Known loose spots of the claims mapping, kept here so they are not mistaken for proof:
  - write-behind `[wb.b]`, "keys flush in first-enqueue order": the order is pinned by `write_behind.partial-flushes-keep-order-and-coalescing` (filed under `[wb.b]`, killed by the mutant `write-behind-coalesced-key-moves-to-the-back`) and, for the plain backlog, by `write_behind.backlog-drains-one-batch-per-interval`, which is filed under `[wb.c]` and killed by `write-behind-newest-first`. The enqueue TIME a coalesced write keeps (rule 2) is not pinned by that vector: a mutant that resets it on coalescing stays green on it.
  - write-through `[wt.e]`: the guard is gone after an EVICTION (vector and mutant exist); no vector shows the EXPIRY of a tombstone, because the vector shape cannot move the clock inside an interleave between a reader's load and its fill.
  - ttl-jitter `[tj.b]`: both inclusive edges (0.1 and 0.2) are pinned; the refusals are pinned only at 0 and at 0.6; a fraction just outside an edge (0.09, 0.21) has no vector.
- The claims table covers all thirteen contracts: 89 numbered rules with an id, 235 table rows (one per vector, 235 vectors). Every numbered rule of a contract carries a claim id (`1. [mv.a] ...`, a short prefix per contract: `as rt wt wb tj st sw ng tt gd ht mv ip`), and the CLAIMS rule of the static check holds a (contract, claim, vector) table: an orphan claim, an orphan vector (each vector sits under exactly one claim), a vector that does not exist, a numbered rule with no id, a contract with no rows in the table, or a claim that no mutant of one of its vectors kills BY A FAILED EXPECTATION (a mutant listed in `CRASH_EXPECTED` does not count) is red. Statements a contract makes but the reference cannot pin (negative caching's key-space bound and replica-lag note) are kept under a `## Not modelled` heading, not as numbered rules. The static check (`scripts/patterns_check.py`, rules INDEX CONTRACT CLAIMS VECTORS SUBJECT TESTS TIME HERMETIC SHADOW; a contract whose guarantee needs an atomic store primitive must say which, per store) guards against honest
  drift: a pattern missing a contract, vectors or a reference subject; a contract that no longer names a vector; a vector no test
  names; a mutant that kills a vector that does not exist; a vector or reference that sleeps; a reference that imports a clock,
  random source, thread, process or network module. It is not a sandbox. Its selftest breaks each rule in a copy and requires
  `FAIL <RULE>:`, and requires honest edits to stay green.
- No sleeping anywhere: time is a counter that `tick`, simulated latency and simulated polls advance.

## What the stores must provide

Five contracts (aside, negative, two-tier, write-through, hot-key replicas) and the stampede lease need an ATOMIC guarded write: a fill accepted
only while a lease is still held, or only if the stored version is not newer. memcached has it (meta commands with a CAS token, or
`gets`/`cas`); Redis needs a server-side script or WATCH/MULTI. `cache-redis` provides two reviewed functions the application role may call by name
(`fill_if_lease` for the lease-guarded fill, `put_if_newer` for the version guard); everything else it does not provide is bounded by the TTL. Each contract has a "Store requirements" section, and a vector for the UNGUARDED variant that shows the bound
(stale until the TTL), so the fallback is specified. The materialized-view and in-process contracts have the section too, and no cache-redis function applies to either (a database, and process memory).

## Not done in this pass

- HTTP, what the second pass left: no real proxy or CDN was exercised, so `contracts/http.md` is proven against its own simulator only (a live lane per product would confirm each rule); out of scope there: range requests, HEAD, `Cache-Status`, targeted `CDN-Cache-Control`, surrogate-key purge, cache groups, `Vary` normalisation, real HTTP-date parsing, field-qualified `private` / `no-cache`. The lint reads a declared routes file and sample headers; it does not fetch anything and cannot see a header a proxy adds afterwards.
- The refresh-ledger check for the materialized-view contract (a staleness query against a real view's last refresh, and the matching alert rules); the contract states the metrics, nothing reads them from a database.
- Not proven, materialized view and in-process cache: nothing here was run against a real Postgres or a real fleet. The Postgres statements in `contracts/materialized_view.md` ("Store requirements") are from documentation knowledge, not run here; the model is a single-threaded script, so true parallel refreshers, lock timeouts and a real change feed (logical decoding, `LISTEN`) are not exercised; a full rebuild in the model sees the committed rows at its start and not a real query's snapshot; the aggregates covered are sum, count, min, max and distinct count over single values (no group by, no joins); a frequency-aware admission policy (W-TinyLFU class) is not specified, the in-process eviction is least recently used; process memory pressure, garbage collection and per-language copy costs are not modelled; the broadcast is modelled as lost or delivered, never delayed (see `contracts/two_tier.md` for delayed).
- Per-key-class metrics (hit ratio per class, hot-key and big-key signals), recording rules and alert rules; the cache modules'
  alerts stay global.
- Client guides: `CLIENT.md` exists in `cache-redis` and `cache-memcached` (commands per contract, TTL rules, errors, metrics); clients for other languages and the HTTP cache are not written.
- Key grammar and versioned value envelopes (`<service>:<schema-version>:<entity>:<id>`); the key-design card is not executable yet.
- Hot-key DETECTION (a per-key counter with a threshold); the guards contract takes the hot set as configuration. Frequency-aware
  admission (W-TinyLFU class); the in-process contract pins entry count and weight with least-recently-used eviction, the two-tier L1 vectors pin entry count only.
- Live lanes: `cache-redis` and `cache-memcached` each prove the guarded operations on their pinned server (the stale-set race, the lease token, the version guard, TTL units); a real Postgres or HTTP product was not exercised, and no lane runs the patterns' own reference against a real store.
- Reference runners for other languages; only the schema is specified.
- `cache-redis` now ships the two functions above and its own live lane for them; cache-redis on a cluster is not run.
- Not modelled: a persisted write-behind queue, a lagging read replica (negative caching), random backoff and serving the previous
  value for the Redis lock (stampede). The matching card bullets carry no cache-patterns tag.
