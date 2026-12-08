# cache-patterns: the cache patterns as contracts, vectors and a runnable reference

The cache modules (`cache-redis`, `cache-memcached`) ship a server and its configuration. This module ships what a SERVICE does
with that server: eleven patterns, each as a short contract (invariants, failure modes, the bound it gives), language-neutral test
vectors, and one reference implementation in Python (standard library only) that the vectors run against. A wrong sentence about
a pattern now fails a test instead of staying green. It is a library with no runtime unit: `unit_kind` is `none`, nothing is
deployed, and the files are placed at `patterns/` and `scripts/` of the repository that adopts it.

| pattern | contract | vectors | decision card it makes executable |
|---|---|---|---|
| cache-aside with delete-on-write, stale-set race | `contracts/aside.md` | 13 | cache-aside-and-invalidation |
| read-through | `contracts/read_through.md` | 5 | cache-aside-and-invalidation |
| write-through, versioned values | `contracts/write_through.md` | 7 | write-path-cache-pattern-choice |
| write-behind, bounded queue, loss window | `contracts/write_behind.md` | 11 | write-path-cache-pattern-choice |
| TTL with jitter | `contracts/ttl_jitter.md` | 8 | ttl-budget-and-jitter |
| stampede: single-flight, lease, early refresh | `contracts/stampede.md` | 15 | stampede-protection-choice |
| stale-while-revalidate, stale-if-error | `contracts/swr.md` | 10 | stale-while-revalidate-and-origin-shield |
| negative caching | `contracts/negative.md` | 9 | negative-caching-and-poisoning |
| two tiers, L1 and L2, invalidation fan-out | `contracts/two_tier.md` | 12 | two-tier-process-and-shared-cache |
| hot-key replicas, big-value cap | `contracts/guards.md` | 9 | hot-key-and-skew-mitigation |
| HTTP caching in a shared cache (proxy, CDN): storing, Vary, validation, Age, stale windows | `contracts/http.md` | 62 | edge-cache-keys-and-ttl-policy, conditional-requests-and-targeted-purge |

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
python3 -I -B patterns/tests/test_patterns.py        # vectors + mutants + honest variants (310 tests)
python3 -I -B scripts/http_cache_lint.py --routes patterns/http/routes.cache.json --samples patterns/http/headers.sample.json
                                                     # the header lint over the example; "http-cache-lint: FINDINGS 0"
bash scripts/patterns-check.sh                       # the static check: ends "patterns-check: FAIL 0"
bash scripts/tests/patterns-selftest.sh              # proves the check can fail; "N ok, M failed"
```
Measured on the CI image (Python 3.14.4, GNU bash 5.3): the vector run and the unit tests take under a second each; the selftest a few seconds.

## What is proven, and how

- Every vector passes on the reference (one test per vector).
- 118 mutants of the reference (patterns and the fake store), one edit each, run after a green control copy; each must turn its NAMED vector red BY A FAILED EXPECTATION (a mutant that is red only because it crashes must be listed in `CRASH_EXPECTED`: 2 are, `xfetch-no-clamp` and `lease-wait-unbounded`), and the edit must
  apply exactly once. 11 honest variants (same behaviour, different code) must leave every vector green.
- The runner is strict: an unknown config key, op, expectation key, metric, call counter or result field fails the vector, and `tasks` of an interleave is a list (schema 2).
- The selftest also assembles the module alone with the repo's assembler and runs the assembled copy's check AND its selftest (CI assembles it nowhere else); a case that cannot run in an environment is reported as skipped, never as ok.
- The HTTP pattern is its own vector shape (`vectors/SCHEMA.md`, "The http pattern") run on `ref/http_cache.py`; every rule of the contract has a vector for the adversarial case, and 47 of the 118 mutants edit that simulator. The HTTP contract's default is strict `s-maxage` (config `strict_s_maxage: true`: an `s-maxage` response is never served stale, not inside a stale window either); `strict_s_maxage: false` is the named opt-in deviation for a CDN documented to honour the windows, and has its own vector. `scripts/http_cache_lint.py` reports contradictions between a service's declared route policy and the headers it emits (12 rules and 3 notes; it refuses a duplicate JSON key, reads list-valued headers and mixed-case names, and does not take a field-qualified `private="x"` for protection; a control and a RED mutation per rule in the selftest, honest header sets that must stay clean).
- The static check (`scripts/patterns_check.py`, rules INDEX CONTRACT VECTORS SUBJECT TESTS TIME HERMETIC SHADOW; a contract whose guarantee needs an atomic store primitive must say which, per store) guards against honest
  drift: a pattern missing a contract, vectors or a reference subject; a contract that no longer names a vector; a vector no test
  names; a mutant that kills a vector that does not exist; a vector or reference that sleeps; a reference that imports a clock,
  random source, thread, process or network module. It is not a sandbox. Its selftest breaks each rule in a copy and requires
  `FAIL <RULE>:`, and requires honest edits to stay green.
- No sleeping anywhere: time is a counter that `tick`, simulated latency and simulated polls advance.

## What the stores must provide

Five contracts (aside, negative, two-tier, write-through, hot-key replicas) and the stampede lease need an ATOMIC guarded write: a fill accepted
only while a lease is still held, or only if the stored version is not newer. memcached has it (meta commands with a CAS token, or
`gets`/`cas`); Redis needs a server-side script or WATCH/MULTI. `cache-redis` as shipped cannot do this: its application role has no
Lua and no MULTI/WATCH. Each contract has a "Store requirements" section, and a vector for the UNGUARDED variant that shows the bound
(stale until the TTL), so the fallback is specified.

## Not done in this pass

- HTTP, what the second pass left: no real proxy or CDN was exercised, so `contracts/http.md` is proven against its own simulator only (a live lane per product would confirm each rule); out of scope there: range requests, HEAD, `Cache-Status`, targeted `CDN-Cache-Control`, surrogate-key purge, cache groups, `Vary` normalisation, real HTTP-date parsing, field-qualified `private` / `no-cache`. The lint reads a declared routes file and sample headers; it does not fetch anything and cannot see a header a proxy adds afterwards.
- The materialized-view-as-cache contract and its refresh-ledger check (a staleness query against the view's last refresh).
- Per-key-class metrics (hit ratio per class, hot-key and big-key signals), recording rules and alert rules; the cache modules'
  alerts stay global.
- Client guides (`CLIENT.md`) for `cache-redis` and `cache-memcached`: connection settings, timeouts, key shape, which command
  carries each pattern (lease: memcached meta `W`/`Z`/`X`, Redis `SET NX PX`; version guard needs an atomic compare the
  cache role may not have).
- Key grammar and versioned value envelopes (`<service>:<schema-version>:<entity>:<id>`); the key-design card is not executable yet.
- Hot-key DETECTION (a per-key counter with a threshold); the guards contract takes the hot set as configuration. Byte-weighted
  L1 accounting and admission (W-TinyLFU); the L1 vectors pin entry count only.
- Live lanes against real Redis, Memcached and Postgres: nothing here has met a real server. The fake store models the
  semantics the contracts rely on (a delete voids a lease, `SET NX` with expiry, version-guarded set), and a live lane must
  confirm each one against the pinned server versions.
- Reference runners for other languages; only the schema is specified.
- Follow-up in `cache-redis` (not edited here): its README says nothing in the cache-aside patterns needs MULTI/EXEC/WATCH
  (around line 39) and offers `SET NX PX` as the lease (around line 62). The stale-set guard and the version guard here do need an
  atomic compare, and `SET NX PX` is only the stampede lock. The README and the ACL example should say so, or grant the verbs.
- Not modelled: a persisted write-behind queue, a lagging read replica (negative caching), random backoff and serving the previous
  value for the Redis lock (stampede). The matching card bullets carry no cache-patterns tag.
