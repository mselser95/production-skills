# redis/ - the cache unit (module `cache-redis`)

A TLS-only, ACL-only, bounded, non-persistent cache with an exporter, alerts and a runbook.

## Engine: Valkey, not Redis

The module id is `cache-redis` because "Redis" names the protocol and its ecosystem (RESP,
`redis_exporter`, go-redis, redis-py, node-redis, fred). The engine is **Valkey**
(Linux Foundation, BSD-3-Clause): Redis moved to RSALv2/SSPLv1 in 2024 and added AGPLv3
for Redis 8, and a template that other teams copy into proprietary images should not push
every adopter into a network-copyleft review. Valkey speaks the same wire protocol, ACL and
TLS model, so clients and the exporter are unchanged. Not legal advice. Anyone who needs
Redis 8 modules (query engine, JSON, vector sets) swaps the image in `image.lock` and the
two compose files and accepts that licence; this template ships strings, hashes and TTLs only.

Pinned: Valkey 9.2.1 (`valkey/valkey:9.2.1-alpine`, multi-arch INDEX digest in `image.lock`,
released 2026-11-26, verified 2026-12-04 so the 7-day minimum release age holds) and
`redis_exporter` v1.99.0 (`observability/image.lock`).

## What is here

| Path | Purpose |
|---|---|
| `compose.yml` | the cache: no published ports, read-only rootfs, caps dropped, non-root, healthcheck, secrets as files |
| `compose.durable.yml` | OPT-IN: AOF + RDB on a volume with `noeviction` |
| `compose.observability.yml` | `redis_exporter` over verified TLS as the `monitor` user |
| `conf/valkey.conf` | `port 0` + `tls-port`, `allkeys-lfu`, `maxmemory`, `save ""`, `appendonly no`, debug/modules off |
| `conf/expected-config.txt` | the declared effective values: static check vs the conf, live check vs `CONFIG GET` |
| `conf/users.acl.example` | `user default off`, `app` (own prefix, `-@dangerous`), `monitor` (read-only), `admin` (break-glass) |
| `bootstrap/` | `tls-init.sh` (TEST certificates), `gen-acl.sh` (hashes the password files into `users.acl`) |
| `observability/` | `required-metrics.txt`, `alerts/` + promtool tests, `RUNBOOK.md`, `exporter-allowlist.txt`, `image.lock` |

Quick start (test secrets): `bash bootstrap/tls-init.sh && bash bootstrap/gen-acl.sh && docker compose up -d`.
Production: certificates from your CA, password files from your secret store, `gen-acl.sh` to render the ACL.

## Security model

- **Linux: set `CACHE_UID` and `CACHE_GID` to the uid/gid that owns the generated secret files** (`CACHE_UID=$(id -u) CACHE_GID=$(id -g) docker compose up -d`). The secrets are 0600; the default 999 (valkey) / 65534 (exporter) cannot read them and the server aborts with "Error loading ACLs ... Permission denied". The same two variables apply to the exporter, which therefore reads its copy of `monitor_password` and `tls_ca` as the same uid. Docker Desktop hides this; a Linux host does not.
- `app` has no MULTI/EXEC/WATCH (transactions): the role is an explicit allowlist and nothing in the cache-aside patterns needs them. Adding `+multi +exec +discard +watch +unwatch` does not widen key access; add them only when a service needs them. Pub/sub is not granted either.

- **TLS only** (`port 0`); TLS 1.2/1.3. `tls-auth-clients optional`: NO client certificate is required; a client
  needs a valid ACL user and password, and verifies the server certificate. Use `yes` for mutual TLS.
- **Users only in the ACL file**, `default` off, no `requirepass`, no `nopass`, hashes not passwords.
  Dangerous commands (FLUSHALL, KEYS, CONFIG, DEBUG, SHUTDOWN, REPLICAOF) are denied with
  `-@dangerous` per user. `rename-command` is deliberately not used: deprecated, unauditable.
- One ACL user per service with a key prefix (`~app:*`): a service cannot GET/SET/DEL another service's keys.
  Enumeration commands that ignore key patterns (SCAN, RANDOMKEY, DBSIZE, KEYS) are NOT granted to services (proven live: NOPERM).
- Not provable here: host kernel settings, managed-service parameter groups, certificate rotation against a real CA.

## Cache patterns (what the application does)

**Cache-aside.** Read: GET, on a miss load from the source of truth, SET with a TTL. Write: update the
source of truth, then DELETE (UNLINK) the key; never SET after a write (stale-write race). The cache is never the
source of truth and the application keeps working, slower, with the cache down: short timeouts
(connect 1-2 s, read/write 100-500 ms), then treat the error as a miss.

**TTL with jitter.** Every SET carries `EX`/`PX`. `ttl = base * (1 + uniform(-j, +j))` with j around
0.1-0.2, so keys written together do not expire together. Cache "not found" with a short TTL (30-60 s).

**Single-flight.** Per key, one in-process load at a time (Go `singleflight`, a per-key promise or lock map in
Python/Node). It collapses N local callers into one load; it does not coordinate across instances.
Across instances an optional `SET lock:<key> <token> NX PX <ttl>` lets the loser serve stale data or retry with jittered
backoff; let the short TTL release it. A compare-and-delete release needs Lua, which is deliberately NOT granted (EVALSHA plus
SCRIPT LOAD is EVAL, and a Lua busy-loop stalls the server); add it only with `busy-reply-threshold` set and a reviewed script.

**XFetch (probabilistic early expiration).** Vattani, Chierichetti, Lowenstein, "Optimal Probabilistic Cache
Stampede Prevention", PVLDB 8(8), 2015. Store `{value, delta, expiry}` where `delta` is the measured recompute
time. On read, recompute early when

    now - delta * beta * ln(rand()) >= expiry        (beta = 1 by default; beta > 1 recomputes earlier)

`rand()` is uniform in (0, 1), so `ln(rand())` is negative and the term pushes `now` forward: the nearer the
expiry and the slower the recompute, the likelier an early refresh, with no locks. Verified against the paper's
text (its XFetch pseudo-code: `value, delta, expiry <- CacheRead(key)`; `if !value or Time() - delta*beta*log(rand()) >= expiry`;
text extracted from the PVLDB PDF with a script, the typeset minus sign decoded from the font glyph; the
optimality claims are the paper's and were not re-derived here).

**Keys.** `<service>:<schema-version>:<entity>:<id>`, e.g. `app:v3:invoice:1234`; bump the version segment when the
serialised shape changes, so old and new binaries coexist without a flush. Small values, no `KEYS` (denied), use
no enumeration for services (SCAN is not granted: it would list other services' keys). If you need to enumerate or bulk-invalidate, keep a per-service key index (a set under your prefix) or give the service its own logical setup. Serialise with a versioned envelope; never trust cached bytes as code.

## Eviction and persistence

`maxmemory` bounds the cache; `allkeys-lfu` evicts the least frequently used keys (switch to `allkeys-lru` if access is
recency-driven and measured hit ratios say so). `volatile-*` policies would let an app that forgets a TTL fill the
instance, so they are not used. `save ""` and `appendonly no`: a restart empties the cache and clients must survive a cold
start. The durable overlay switches to `noeviction` and AOF; mixing durable data with an `allkeys-*` policy is a design error.

## Gates

`make check-fast` (static, hermetic) · `make verify` (+ promtool in the pinned image) · `make test` (live: real server and
exporter, `CONFIG GET` matrix, ACL NOPERM matrix, TLS-only, eviction, restart, durable overlay, scrape vs `required-metrics.txt`).
