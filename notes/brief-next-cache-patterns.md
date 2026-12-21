# Brief: cache PATTERNS library (caches and queues expansion, part 1)
Recon of origin/master of production-skills, 2026-12-07. Read-only; nothing in the repo was edited, built or run.

## 1. What exists today and the gap
Modules (prod-new/modules): `cache-redis` (unit `redis`, kind cache, language redis), `cache-memcached`.
- cache-redis ships: `redis/conf/valkey.conf` (Valkey 9.2.1 pinned by index digest in image.lock; `port 0` + tls-port, `allkeys-lfu`,
  maxmemory 256 MiB, `save ""`, `appendonly no`, debug/modules off), `conf/expected-config.txt` (declared values; static check vs
  conf, live check vs CONFIG GET), `conf/users.acl.example` (default off, `app` on `~app:*` with `-@dangerous`, no
  MULTI/EXEC/Lua/SCAN, `monitor`, `admin`), `compose.durable.yml` (AOF+noeviction opt-in), `compose.observability.yml`,
  `observability/{required-metrics.txt, alerts/redis.rules(.test).yml, RUNBOOK.md, exporter-allowlist.txt}`.
  Gates: `scripts/cache-check.sh` (static: manifest, pins, conf == declared, ACL rule order, compose hardening, durable overlay,
  exporter, alert/metric parity, secrets, docs), `scripts/tests/cache-selftest.sh` (control green + one mutation per rule, each
  asserted applied), `scripts/cache-live.sh` (Docker: CONFIG GET matrix, ACL NOPERM matrix, CLIENT TRACKING must not leak other
  prefixes, TLS-only, eviction, restart, durable overlay, scrape vs required-metrics, promtool).
  Alerts (7): CacheDown, CacheExporterAbsent, CacheEvictions, CacheHitRatioLow, CacheMemoryNearMax, CacheClientsNearMax,
  CacheRejectedConnections.
- README "Cache patterns" already states, as PROSE: cache-aside (delete after write, never set), TTL jitter, negative caching 30-60 s,
  single-flight (in-process; cross-instance `SET lock NX PX`, no Lua release), XFetch (formula verified against the PVLDB paper),
  key shape `<service>:<schema-version>:<entity>:<id>`, client timeouts, "the cache is never the source of truth".
- cache-memcached ships: `ring.json` (one ring for all clients), meta-protocol leases (W/Z/X flags, `md key I`) proven live, flags
  rationale, "memcached or Redis" choice, 10 alerts, probe script `cache-memcached-probe.py`, check + selftest + live.
- Cards already deciding things (prod-architect/cards): `cache-aside-and-invalidation` (whether to cache, staleness budget, >20:1 reads,
  tools cache-memcached/cache-redis), `cache-consistency-at-scale` (consistency token, own-writes), `cache-sizing-and-admission`
  (hot-set sizing, TinyLFU, in-process vs remote), `hot-key-and-skew-mitigation` (short TTL + coalescing, key splitting),
  `idempotency-and-retries`, `backpressure-and-overload`, `derived-data-and-reprocessing`, `htap-replica-for-analytics`
  (read offload), `leader-follower-read-consistency`, `search-index-vs-database`, `observability-from-day-one`.
- Other modules show the house shape: db-mongo/cassandra/clickhouse each ship `CLIENT.md` ("Client defaults for every service").
  Notes: origin/goal/state `notes/research/cache-redis.md` (engine decision, sources), `notes/brief-module-db.md` (anatomy, "check must
  PARSE", fail-closed allowlists, one settings table used by hermetic check AND live read-back).

GAPS (ranked):
 G1. The patterns are prose. Nothing executes or proves XFetch, jitter, single-flight, delete-after-commit, negative caching or the
     key-version rule; a wrong sentence in the README stays green forever. No CLIENT.md in either cache module (db-* modules have one).
 G2. Scope is remote-cache only. No in-process cache contract (bounds, admission, invalidation across instances), no HTTP/CDN header
     contract, no materialized-view-as-cache contract; cards mention in-process only as a decision.
 G3. Observability stops at global counters: no hit ratio per key class, no latency or slowlog/latencystat alert, no fragmentation
     alert (metric is `dashboard-only`), no hot-key/big-key signal, no replication/failover alert, no memory-per-key-class view.
 G4. Valkey is named in the README and the conf but the module id, the metrics prefix and the alert names say redis/cache; the
     compatibility facts (see 9) are not recorded where a template adopter looks. No Valkey-version-specific features (hash field
     expiration since 9.0, conditional commands in 9.2) are placed in any contract.
 G5. App ACL has no MULTI/EXEC/Lua, so cross-instance lock release and "set only if version greater" cannot be done safely; the README
     points at a "reviewed script" that does not exist. Not verified here whether Valkey 9.2 conditional SET removes the need (see 9).

## 2. Deliverable shape (recommendation)
ONE new module `cache-patterns` (unit kind `docs`-style or `library`; needs an assembler row, orchestrator wiring task) PLUS small edits to
the two existing cache modules. Reason: the existing modules are infrastructure units (compose + conf); patterns span three languages-worth
of services and three layers (process, edge, database). A docs-only library fails the repo standard; per-language code in 8 languages is
unmaintainable. So: language-NEUTRAL contracts + conformance vectors (JSON test cases) + ONE hermetic reference implementation in Python
stdlib (what the gates already use) driven against an in-memory fake store and a fake clock, + a per-language adoption table (library name,
the vectors it must pass). Services in other languages run the vectors in their own CI (a vector runner spec, not code for 8 stacks).
Every pattern has a contract file, vectors, and a mutation in the selftest that turns the reference red.
Alternatives rejected: (a) only extend README prose (G1 stays); (b) a module per language (cost x8, drift); (c) live-only tests (needs
containers, host disk floor).

## 3. File tree (proposed)
```
prod-new/modules/cache-patterns/module.json          # placement patterns/** + scripts/** -> root
  patterns/README.md  patterns/INDEX.md               # decision flow: which pattern, which card
  patterns/contracts/{aside,read-through,write-through,write-behind,refresh-ahead,stampede,negative,keys-versioning,
                      invalidation-bus,inprocess,http-headers,matview}.md
  patterns/vectors/*.json                             # language-neutral cases: ops, clock ticks, expected store/origin calls
  patterns/ref/py/{store.py,clock.py,aside.py,xfetch.py,singleflight.py,swr.py,keys.py,inprocess.py}  # reference, stdlib only
  patterns/http/{routes.example.yaml,headers_lint.py}  # route class -> required Cache-Control; fixture responses
  patterns/matview/{refresh-contract.md,matview.example.sql,staleness.sql}
  patterns/languages.md                               # lib per language + required vectors
  patterns/observability/{key-classes.md,recording-rules.yml,recording-rules.test.yml}
  scripts/patterns-check.sh  scripts/patterns-run-vectors.py  scripts/tests/patterns-selftest.sh
  scripts/patterns-live.sh                            # optional lane, section 5
Edits: cache-redis/redis/CLIENT.md (new), cache-memcached/memcached/CLIENT.md (new), README pointers, required-metrics additions.
```

## 4. Patterns, contracts, failure modes, gate and mutation
Every row: contract -> failure mode it prevents -> hermetic gate (vector run on reference + static lint) -> mutation that must go RED.
1. Cache-aside (read, miss, load, SET with TTL; write: commit, THEN delete/UNLINK; never SET on write). Failure: stale-write race (reader loads old
   row, writer commits and deletes, reader sets old value). Vector: interleaved reader/writer trace with a fake clock; expected final = miss.
   Mutation: write path does SET instead of DELETE, or deletes BEFORE commit -> trace vector fails.
2. Read-through / write-through / write-behind / refresh-ahead: contract states who owns the loader, error semantics and the loss window.
   Write-through: store-then-cache, cache failure must not fail the write (or must, stated). Write-behind: queue bound, loss window on crash,
   ordering per key; recommend NOT as default (loses acknowledged writes; point to outbox in the other brief). Refresh-ahead: refresh at
   fraction f of TTL, only for keys read in the last window, bounded refresh concurrency. Mutations: unbounded refresh queue; ack before
   durable write for write-through.
3. Stampede (single-flight per key in process; XFetch probabilistic early expiry with stored delta; cross-instance lease via `SET NX PX`
   with token; memcached meta `W/Z`). Failure: N callers hit origin on expiry. Vector: 100 concurrent gets on one expiring key -> origin
   called once (single-flight) / origin calls over a jittered window bounded (XFetch, seeded RNG, beta). Mutation: drop the per-key lock; set
   RNG sign wrong (late instead of early expiry); lease without TTL (deadlock) -> red.
4. TTL with jitter + negative caching: ttl = base*(1+-j), j in [0.1,0.2]; not-found cached 30-60 s with a distinct marker so a later create
   invalidates it. Vector: 1000 writes spread >= x%; negative entry cleared by create. Mutation: j=0.
5. Keys and versioned values: `<svc>:<schemaV>:<entity>:<id>`, max key length, no raw user input, delimiter (the .NET doc shows the
   `order42123` collision), tenant in key; value envelope `{v, created, delta, payload}`. Vector: old binary reads new envelope -> miss not
   crash; unknown version is a miss. Mutation: key builder without delimiter -> collision vector red. Static lint: key literals in examples
   match the grammar.
6. Consistency after writes: delete after commit (outbox/after-commit hook), short lease on miss during the delete window, consistency token
   for own-writes (card cache-consistency-at-scale). Failure: delete lost (crash between commit and delete) -> TTL is the backstop; contract
   states max staleness = TTL; vector asserts every key class has a TTL. Mutation: key class with no TTL -> lint red.
7. In-process cache (L1): bounded by weight and count, admission (W-TinyLFU where the library has it), TTL + jitter, single-flight loader,
   negative entries, stats exposed, never caches mutable shared objects. Cross-instance invalidation options, ranked: (a) short TTL only
   (simplest; staleness = TTL), (b) versioned keys (a version counter in the remote cache, read per request or per N ms), (c) pub/sub
   broadcast of invalidations (lost messages happen: TTL backstop mandatory), (d) client tracking (server-assisted; Valkey/Redis; ACL-scoped
   so it cannot leak other prefixes, already probed live). Contract states the staleness bound for each. Vector: two simulated instances +
   a lossy bus -> stale entry bounded by TTL. Mutation: bus never delivers AND no TTL -> unbounded staleness vector red.
   Memory accounting: weigh by bytes, not entries; budget as share of container limit; no unbounded map as "cache" (lint on examples).
8. HTTP/CDN: route classes -> required headers. Table: public static immutable (`public, max-age=31536000, immutable`, fingerprinted URL);
   public dynamic (`s-maxage`, `stale-while-revalidate`, `stale-if-error`, ETag); private per-user (`private, no-cache` + ETag);
   sensitive (`no-store`; authenticated and token-bearing responses, PII, 3xx with Set-Cookie); errors (short or none). Validators:
   strong ETag from content hash; 304 path returns the same Cache-Control. Vary: only on headers that really change the body
   (Accept-Encoding, Accept-Language normalised); never Vary: Cookie on a public route; never Vary: * . Surrogate keys + purge by key
   (vendor header names differ: contract keeps them as a parameter). Gate: `headers_lint.py` over recorded fixture responses (hermetic):
   asserts per route class; plus a tiny cache simulator implementing RFC 9111 storage rules for the vectors (shared cache must not store
   Authorization responses without public/s-maxage; Vary matching; invalidation on unsafe methods). Mutations: remove `private` from a
   per-user route; add Vary: Cookie; drop `no-store` from /account -> red.
9. Materialized view as cache: refresh strategy (`REFRESH MATERIALIZED VIEW CONCURRENTLY` needs a unique index; scheduled vs on-change;
   incremental via summary table + outbox), staleness contract: a `staleness` query (max(now - refreshed_at)) exposed as a metric and an
   alert; a reader contract (accepts stale <= N s, shows as-of). Gate: SQL parsed (no grep): unique index exists for every CONCURRENTLY view,
   every view has a refresh row in a `matview_refresh` ledger. Mutation: remove the unique index; remove the ledger row. Live: real refresh
   under concurrent reads (section 5). Hand-off: prod-db-expert owns view plans.
10. Hot keys and big keys: detect (per-key-class counters, size histogram at write time in the client wrapper), mitigate (local L1 for hot
   keys, key replication `k#0..k#n` for reads, split big values; hard cap on value size, default 100 KiB, reject above). Mutation: raise
   the cap in an example -> lint red.
11. Observability (per key class): client wrapper contract emits `cache_requests_total{class,outcome=hit|miss|stale|error}`, load latency
   histogram, `cache_bytes{class}`; server: evictions, latency percentiles, memory fragmentation (alert, not dashboard-only), slowlog length.
   Recording rules + promtool tests with a firing and a non-firing case per alert (house rule). Mutation: delete a test case -> parity red.
12. Security: ACL per service and prefix (exists), TLS-only (exists), no `-@dangerous` (exists), keys never embed secrets/PII, cached
   values for authenticated data are scoped by tenant/user in the key, `CLIENT TRACKING` scoped. Add vector: cache key for a private route
   includes principal id. Mutation: key without principal -> red.
13. Valkey named explicitly: contracts say "Valkey (Redis-protocol)"; list which commands each pattern uses; mark Valkey 9.x-only features
   (hash field expiration, conditional SET) as optional with a fallback; the conf-parity table covers them if adopted.

## 5. Needs a container or live lane (not in the hermetic gate)
- Real Valkey for the cross-instance lease, XFetch under real clocks, CLIENT TRACKING invalidation delivery, hash field expiration (9.x),
  pub/sub loss (kill subscriber): extends `cache-live.sh` (needs Docker; host is under a disk floor, so keep it a manual lane).
- Real Postgres for materialized-view refresh under read load and `pg_matviews` staleness: lives in the db-postgres live lane.
- A real CDN/Varnish-class cache for purge/surrogate keys: out of scope; the simulator is a model, say so. Not-validated item.

## 6. Cards to add or link
Link (exist): cache-aside-and-invalidation, cache-consistency-at-scale, cache-sizing-and-admission, hot-key-and-skew-mitigation,
idempotency-and-retries. Add: `http-caching-and-cdn` (route classes, validators, stale-* , purge; tools cache-patterns), `in-process-cache-design`
(sizing vs remote, invalidation options with staleness bound), `materialized-view-as-cache` (refresh vs staleness, hands to prod-db-expert),
`cache-stampede-protection` (lock vs lease vs XFetch vs SWR; tools). Cards follow the existing frontmatter (id, cite, evidence,
thresholds: derived, decision, tools, related) and need `[own: ...]` tags on heuristics.

## 7. Implementer task slices (each <= ~40 calls, disjoint files, Sonnet implements)
 T1 module skeleton + contracts docs 1-6 + patterns/INDEX (docs only, `patterns/contracts/*`, module.json). [assembler row = orchestrator]
 T2 reference implementation + vectors for 1,3,4,5 (`patterns/ref/py/{store,clock,aside,xfetch,singleflight,keys}.py`, `vectors/{aside,stampede,keys}.json`,
    `scripts/patterns-run-vectors.py`).
 T3 in-process + invalidation vectors (7) (`ref/py/inprocess.py`, `vectors/inprocess.json`, `contracts/inprocess.md`, `invalidation-bus.md`) and `languages.md`.
 T4 HTTP: `patterns/http/*`, `vectors/http.json`, route classes, RFC 9111 mini simulator.
 T5 matview: `patterns/matview/*` + SQL parser gate section in `patterns-check.sh` (coordinate: check.sh is shared, so T5 owns only its own
    function file `scripts/patterns_matview_check.py`).
 T6 observability: `patterns/observability/*`, additions to `cache-redis/redis/observability/{required-metrics.txt, alerts/*}` (per class hit ratio,
    latency, fragmentation, replication) with promtool cases; update RUNBOOK anchors.
 T7 selftest: one mutation per rule across T2-T6 (`scripts/tests/patterns-selftest.sh`), count guard; runs last.
 T8 CLIENT.md for cache-redis and cache-memcached + the Valkey compatibility section (facts in section 9). Prerequisite: none.
 T9 cards (4 new) + link edits. prod-validator reviews each slice; prod-validator re-proves mutations.

## 8. Open questions for the owner
 Q1 One reference language (Python) plus vectors, or must Go/Node/Java get runnable reference code in the repo? (cost x per language)
 Q2 Rename `cache-redis` to a neutral id (`cache-valkey`)? Today the id stays for ecosystem reasons (README); renaming touches assembler, CI matrix, docs.
 Q3 Is pub/sub-based invalidation allowed to be the primary mechanism, or only TTL + versioned keys as recommended here?
 Q4 Which CDN do services actually run behind? Purge and surrogate-key header names are vendor-specific.
 Q5 Default value-size cap (100 KiB proposed) and default TTL ceiling per key class.
 Q6 Do materialized views belong in this module or in db-postgres? Proposed: contract here, SQL gate here, plans via prod-db-expert.

## 9. Sources (fetched 2026-12-07 unless noted) and NOT verified
- https://valkey.io/blog/ : 9.2 released 2026-11-19 (forkless snapshots, compression in replication, ACL roles, Path Hash type, conditional commands);
  9.1 2026-05-19; 9.0 2025-10-21 (hash field expiration); 8.1 2025-04-02; 8.0 2024-09-16. (README pins 9.2.1 released 2026-11-26: not re-checked.)
- https://valkey.io/topics/migration/ : drop-in for Redis OSS <= 7.2.x; RESP2/RESP3; INFO still says redis_version 7.2.4, use valkey_version;
  RDB from Redis CE >= 7.4 NOT readable by Valkey. Page silent on JSON, vector sets, modules.
- https://redis.io/blog/agplv3/ (published 2025-05-01, updated 2026-12-02): Redis moved to SSPL/RSAL in March 2024; AGPLv3 added from Redis 8;
  JSON, time series, probabilistic types, query engine, vector sets folded into core 8. (Licence texts and counsel review not done.)
- https://www.rfc-editor.org/rfc/rfc9111 (first 100k of 111k chars read): no-store, no-cache, private, public, Vary matching, Authorization rule,
  s-maxage, unsafe-method invalidation, Age. https://www.rfc-editor.org/rfc/rfc5861 : stale-while-revalidate / stale-if-error (Informational,
  advisory, SWR triggered by a request).
- https://github.com/ben-manes/caffeine/wiki/Efficiency : W-TinyLFU, 4-bit CountMin sketch ~8 bytes/entry, adaptive window.
- https://github.com/maypok86/otter (Go; adaptive W-TinyLFU, deduplicated loads, v2, Go >= 1.24); https://github.com/moka-rs/moka (Rust; TinyLFU-style,
  TTL/TTI, weigher, get_with; single-flight semantics NOT confirmed by the page).
- https://learn.microsoft.com/en-us/aspnet/core/performance/caching/hybrid (updated 2026-12-03): HybridCache L1+L2, per-instance single-flight only, tag
  invalidation is logical and local servers' L1 is not invalidated, 1 MiB payload / 1024-char key defaults, key-collision warning.
- Repo internal: the cards, notes and module files named in section 1 (read via `git show origin/master:` and `origin/goal/state:`).
NOT VERIFIED: Node (lru-cache), Python (cachetools), Java (Caffeine API), PHP (APCu, Symfony Cache), Ruby (Rails.cache / stampede options) library
details: named from background knowledge only, must be checked per language in T3. Valkey 9.2 "conditional commands" exact semantics; whether
`app` ACL needs new commands for them. Valkey hot-key tooling (`--hotkeys`, `OBJECT FREQ`) and `latencystat` metric names in redis_exporter 1.99.0.
Vendor CDN purge APIs. Whether the assembler accepts a docs-only unit (needs `FIXED_PATHS` row per brief-module-db.md). The 20:1 and 100 KiB figures
are planning heuristics. None of the gates in this brief were built or run.
