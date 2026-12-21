# Research note: module `cache-redis` (2026-12-04)

Unit: kind `cache`, language `redis`, path `redis`. Shape copied from `db-postgres` on origin/master (module.json with
`units[]` + `placement`, `<unit>/image.lock` line format `key = value` pinned by multi-arch INDEX digest, a separate
`observability/image.lock` for the exporter, `compose.yml`, `conf/`, `bootstrap/`, `observability/{RUNBOOK.md,
required-metrics.txt,exporter-allowlist.txt,parity-check.sh,alerts/*.rules.yml + *.rules.test.yml}`, `scripts/*-check.sh`
+ `scripts/tests/*-selftest.sh` with mutations, `secrets/*.example`).

## 1. Decision: Valkey, module id stays `cache-redis`

Recommendation: **Valkey (BSD-3-Clause, Linux Foundation) is the engine; the module id stays `cache-redis`** (fixed by
the brief; "Redis" names the protocol and ecosystem: RESP, redis_exporter, go-redis). State this in the README and in
`image.lock` comments, so nobody hunts for a Redis image.

Why:
- Redis licensing history: Mar 2024 moved from BSD to RSALv2/SSPLv1 (neither OSI-approved); Redis 8 (May 2025) added
  AGPLv3 as a third option. Source: https://redis.io/blog/agplv3/ (fetched; Redis's own post: SSPL "lacks the
  requisites" for OSI approval; AGPL added "starting with Redis 8").
- AGPLv3 is OSI-approved, but a template that other teams instantiate into proprietary repos/images pushes every
  adopter to a legal review of network-copyleft (section 13). BSD has none. Valkey: announced by the Linux Foundation
  2024-03-28, BSD 3-clause, backers AWS, Google Cloud, Oracle, Ericsson, Snap, open governance
  (https://www.linuxfoundation.org/press/linux-foundation-launches-open-source-valkey-community, fetched).
- Wire-compatible (RESP2/RESP3, same ACL/TLS/INFO model, same clients). redis_exporter says it "Supports Valkey 7.x,
  8.x, 9.x (and Redis)" (https://github.com/oliver006/redis_exporter, fetched). fred.rs describes itself as "An async
  client for Valkey and Redis" (fetched).
- Caveat to document: Valkey diverges from Redis 8 features (no Redis Query Engine, JSON, vector sets in core; Valkey
  has its own modules). The module is a CACHE: strings/hashes/TTL only. Anyone needing Redis 8 modules swaps the image
  lock and accepts the licence; gates must not depend on Valkey-only config names (UNVERIFIED which differ).
- Not legal advice: I did not fetch the licence texts; the AGPL-network-clause point is general knowledge, mark
  UNVERIFIED for any adopter's counsel.

## 2. Sources (fetched unless marked)

| URL | Taken |
|---|---|
| https://valkey.io/download/ | stable lines + dates, image tags |
| https://api.github.com/repos/valkey-io/valkey/releases/latest | tag 9.2.1, 2026-11-26 |
| https://redis.io/docs/latest/operate/oss_and_stack/stack-with-enterprise/release-notes/redisce/ | Redis OSS latest v8.12.0 (Nov 2026); lines 8.0 (May 2025) ... 8.12 |
| https://valkey.io/topics/acl/ | `ACL SETUSER default off`, `aclfile`, `-@dangerous` (FLUSHALL, KEYS, CONFIG, DEBUG named dangerous), `%R~`/`%W~` key perms, selectors |
| https://valkey.io/topics/tls/ | `port 0`, `tls-port`, `tls-cert-file`, `tls-key-file`, `tls-ca-cert-file`, `tls-auth-clients` (default on) |
| https://valkey.io/topics/security/ | trusted-environment model, `bind`, protected-mode semantics, ACL preferred over requirepass, FLUSHALL warning |
| https://raw.githubusercontent.com/valkey-io/valkey/unstable/valkey.conf (first 100k chars) | `rename-command` marked "DEPRECATED"; `protected-mode yes`; `enable-protected-configs`, `enable-debug-command`, `enable-module-command` default no; `tls-protocols "TLSv1.2 TLSv1.3"`; `maxmemory-policy noeviction` default |
| https://valkey.io/topics/lru-cache/ | maxmemory semantics, allkeys-lru vs lfu, lfu-log-factor 10, lfu-decay-time 1, maxmemory-samples 5 (10 near-exact) |
| https://valkey.io/topics/persistence/ | `save ""` + AOF off = no persistence "sometimes used when acting as a cache"; appendfsync everysec default; RDB+AOF for durability |
| https://valkey.io/commands/config-get/ | CONFIG GET multi-pattern (7.0+), @admin/@dangerous; page has NO config-validation flag |
| https://github.com/oliver006/redis_exporter | flags/env, TLS flags, MIT; latest tag v1.99.0 (2026-11-24) via GitHub API |
| https://github.com/redis/go-redis | v9 module, Protocol 2 or 3, needs go 1.26 (as of fetch) |
| https://redis.readthedocs.io/en/stable/connections.html | redis-py defaults: socket_timeout 5s, socket_connect_timeout 5s, health_check_interval 0, retry_on_timeout False, ssl_check_hostname True |
| https://github.com/redis/node-redis | v5 split pool into `RedisClientPool`; client-side caching needs RESP3 |
| https://github.com/aembke/fred.rs | RESP2/3, Valkey, rustls feature, round-robin pool, Apache-2.0/MIT |
| https://www.vldb.org/pvldb/vol8/p886-vattani.pdf | Vattani, Chierichetti, Lowenstein, "Optimal Probabilistic Cache Stampede Prevention", PVLDB 8(8) 2015. PDF fetch returned compressed streams: the XFetch formula below is from memory, UNVERIFIED by fetch |
| CIS Benchmark for Redis | web search found NO CIS Redis (or Valkey) benchmark. Treat as non-existent; UNVERIFIED that none is in the member-only WorkBench |

Not fetched, UNVERIFIED: Redis security docs page (redis.io/docs/latest/operate/oss_and_stack/management/security/),
go-redis option defaults, node-redis `reconnectStrategy` defaults, redis_exporter full metric list, Valkey support/EOL
policy (valkey.io says nothing formal), awesome-prometheus-alerts Redis rules (fetch was truncated).

## 3. Pinned versions

- Valkey **9.2.1** (released 2026-11-26), latest stable. Maintained lines on download page: 9.2, 9.1, 9.0, 8.1, 8.0, 7.2;
  no formal support window or EOL dates published there (UNVERIFIED policy). Rule for the module: track the newest
  patch of the pinned minor; the stale-pin gate (as db-postgres: WARN 180 d, FAIL 365 d) substitutes for an EOL table.
- Image: `valkey/valkey:9.2.1-alpine` (also `9.2.1`, `9.2.1-trixie`, `9.2.1-alpine3.24`). Docker Hub official-org image.
  Pulled and inspected on host (24.8 MB, arm64 resolved):
  **digest (as returned by `docker pull`, this is the INDEX digest for the tag):
  `sha256:3ad5a213cb1bc2fd4a113c89b6248a88655a6bf1dda69519d04e03cd3e3d2742`**. The builder must re-verify it is the
  multi-arch index (not the arm64 manifest) via the registry HTTP API as db-postgres did; I did not.
- Exporter: `oliver006/redis_exporter` v1.99.0 (2026-11-24); also on `quay.io/` and `ghcr.io/oliver006/redis_exporter`;
  `:alpine` tag has a shell. digest: to be pinned. MIT.
- promtool: use the version db-postgres' observability lock already pins (read it, do not invent).
- Image runs `valkey-server` as the `valkey` user in the official image (UNVERIFIED; check `docker run --entrypoint id`).

## 4. Secure defaults

Config `conf/valkey.conf` (all names confirmed in fetched docs unless noted):
```
bind 0.0.0.0 -::*            # inside the container; publish only on an internal compose network, never ports: on 0.0.0.0
protected-mode yes           # default; with ACLs it is moot but keep as defence in depth
port 0                       # TLS only (docs: "port 0" disables non-TLS)
tls-port 6379
tls-cert-file /run/secrets/tls_cert
tls-key-file  /run/secrets/tls_key
tls-ca-cert-file /run/secrets/tls_ca
tls-auth-clients optional    # or yes for mTLS; docs: default is client-cert required
tls-protocols "TLSv1.2 TLSv1.3"
aclfile /run/secrets/users.acl   # users NOT also in valkey.conf (docs: forbidden)
enable-debug-command no
enable-protected-configs no
enable-module-command no
lazyfree-lazy-user-flush yes
maxmemory 256mb
maxmemory-policy allkeys-lfu     # see section 5
save ""
appendonly no
```
- **No default user.** ACL file: `user default off` (docs: default off means connections start unauthenticated and must
  AUTH/HELLO; nothing is reachable). Then least-privilege users, all `on`, with `>password` (or `#sha256hex`) and key
  patterns:
  - `app`: `on ~app:* -@all +@read +@write +@keyspace +@string +@hash +@connection +eval +evalsha -@dangerous resetchannels`
    (drop `+eval*` when no Lua ships). Per-service prefix `~<service>:*`; `%R~shared:*` for read-only shared keys.
  - `monitor` (exporter): `on ~* %R~* -@all +client|list +info +ping +config|get +slowlog|get +latency|latest +latency|histogram +memory|usage +dbsize +scan +type +llen +xinfo +pfcount +hlen +zcard +scard +strlen +exists`
    (UNVERIFIED exact set the exporter needs: determine by running it with `-@all` and watching NOPERM errors; this IS the
    module's bootstrap test).
  - `admin`: `+@all -debug`, no network exposure, used by `redis-cli` in break-glass only.
- **Dangerous commands: use ACL `-@dangerous` (FLUSHALL, KEYS, CONFIG, DEBUG, SHUTDOWN, REPLICAOF ...), NOT
  `rename-command`.** valkey.conf marks `rename-command` "DEPRECATED"; renaming breaks replication/AOF tooling and is
  not auditable. The gate checks the ACL file for `-@dangerous` on every non-admin user; a non-vacuous mutation removes it.
- `enable-debug-command no`, `enable-protected-configs no` close the config-write route for non-local connections.
- Secrets as files (as db-postgres): `secrets/*.example`, real files gitignored, compose `secrets:`; passwords never in
  env or command line (`ps`-visible). Exporter uses `REDIS_PASSWORD_FILE` + `REDIS_USER` (confirmed).
- Exporter TLS: `rediss://` addr, `--tls-ca-cert-file`, `--tls-client-cert-file/--tls-client-key-file`, and never
  `--skip-tls-verification` (gate greps for it).
- Container hardening: `read_only: true`, tmpfs for `/data`, `cap_drop: [ALL]`, `security_opt: [no-new-privileges]`,
  non-root, `pids_limit`, memory limit = maxmemory + ~25-50 % headroom (fork/COW, buffers; Valkey docs: replication
  and AOF buffers are NOT counted by maxmemory).
- Supply chain: image by digest; exporter by digest; `image.lock` with `verified_utc`; no `latest`.
- THP warning appears under `--check-system` (observed on host); document `vm.overcommit_memory=1` and THP madvise in
  the RUNBOOK as a HOST fact, not provable in compose.

## 5. Operability

**Health/readiness:** compose healthcheck `valkey-cli --tls --cacert ... --user monitor --pass ... ping` (password via
file/`--askpass` style; never on the command line in production compose; UNVERIFIED which flag form the image's
`valkey-cli` supports, test). Readiness after load: `INFO persistence` `loading:0`.

**Memory + eviction (cache):**
- `maxmemory` must be set; default 0 = unbounded (docs). Eviction triggers when `used_memory - mem_not_counted_for_evict > maxmemory`.
- Default policy `noeviction` makes a cache return OOM errors on write: wrong for a cache. Pick `allkeys-lfu` for the
  template default and justify: Valkey docs call `allkeys-lru` "a good pick if you are unsure" and say `allkeys-lfu`
  "may work better (better hits/misses ratio) in certain cases". Template choice: **allkeys-lfu** with
  `lfu-log-factor 10`, `lfu-decay-time 1`, `maxmemory-samples 10`, because a shared cache with scan-like one-off reads
  is exactly the case LFU protects against; README tells adopters to switch to `allkeys-lru` if access is recency-driven
  and to compare the measured hit ratio. (Judgment, not a docs mandate.)
- `volatile-*` policies only evict keys with TTL; if the app forgets a TTL the instance fills and OOMs. Hence `allkeys-*`
  and a lint that app keys carry TTLs (client wrapper, section 7).

**Persistence:** pure cache = `save ""`, `appendonly no` (docs: valid for a cache). Restart empties the cache: the app
must tolerate a cold start (warm-up, stampede protection). Durable variant (opt-in overlay `compose.durable.yml`):
`appendonly yes`, `appendfsync everysec` (docs default; loses ~1 s), plus periodic RDB (docs: AOF alone discouraged;
use both for PostgreSQL-like safety). Mixing durable data with `allkeys-*` eviction is a design error: say so; durable
use requires `noeviction` or `volatile-*`. Backup/restore: for the durable overlay `BGSAVE` + copy `dump.rdb`;
restore drill in the selftest (write, SAVE, restart, read). Cache variant has nothing to back up.

**Exporter + metrics** (oliver006/redis_exporter; names below are the exporter's usual names from memory, only
`redis_memory_max_bytes` and `redis_config_maxmemory` were seen in the fetched page: verify all via a live scrape, as
db-postgres' `db-scrape-test.sh` does; that scrape IS the required-metrics gate):

| Need | Metric (UNVERIFIED unless live-scraped) | Alert (proposal; thresholds are conventions, not sourced) |
|---|---|---|
| liveness | `redis_up` | `== 0` for 1m critical |
| memory | `redis_memory_used_bytes / redis_memory_max_bytes` | > 0.9 for 10m warn (cache at maxmemory is normal under LFU; alert only if evictions are also high) |
| evictions | `rate(redis_evicted_keys_total[5m])` | > 0 sustained 15m warn = undersized cache |
| hit ratio | `rate(redis_keyspace_hits_total[5m]) / (hits+misses)` | < 0.8 for 15m warn, guard with `> 0` traffic |
| clients | `redis_connected_clients`, `redis_rejected_connections_total`, `redis_blocked_clients` | rejected rate > 0 critical; connected > 0.8*maxclients warn (`redis_config_maxclients`) |
| latency | `redis_commands_duration_seconds_total / redis_commands_total`; `redis_latency_percentiles_usec` (needs `latency-tracking yes`, default in 7+, UNVERIFIED) | p99 > threshold, set per adopter |
| fragmentation | `redis_mem_fragmentation_ratio` | > 1.5 or < 1 for 30m warn |
| persistence (durable overlay) | `redis_rdb_last_save_timestamp_seconds`, `redis_aof_last_write_status` | stale save > 1 h |
| slow commands | `redis_slowlog_length` | informational |
| scrape health | `up{job="redis"}` | `== 0` |

`observability/` layout mirrors db-postgres: `required-metrics.txt` (names the live scrape must contain),
`exporter-allowlist.txt` (flags allowed; forbids `--skip-tls-verification`, `--redis.password=`), `parity-check.sh`
(compose pin == `observability/image.lock`), `alerts/redis.rules.yml` + `redis.rules.test.yml` run by
`promtool check rules` and `promtool test rules` (series for up/0, evictions, hit ratio drop, rejected connections;
each alert needs one firing and one non-firing case).

Capacity knobs: `maxmemory`, `maxclients` (default 10000), `maxmemory-clients` (per-client eviction, UNVERIFIED in
Valkey 9), `client-output-buffer-limit`, `timeout` (idle close, e.g. 300), `tcp-keepalive 300`, `slowlog-log-slower-than`,
`latency-monitor-threshold`.

## 6. Cache patterns (module README + a tiny reference wrapper per language)

- **Cache-aside** (read: GET -> miss -> load from source of truth -> SET with TTL; write: update source, then DELETE the key,
  never SET-after-write, to avoid the stale-write race). Cache is never the source of truth; the app works (slower) with
  Redis down: circuit/timeout, then fall through to the source.
- **TTL + jitter:** every SET carries `EX`/`PX`; `ttl = base * (1 + uniform(-j, +j))`, j about 0.1-0.2, so keys written together
  do not expire together. Negative caching with a short TTL (30-60 s) for "not found".
- **Stampede protection**, layered:
  1. In-process single-flight per key (Go `golang.org/x/sync/singleflight`; Python/Node: per-key promise/lock map).
     Collapses N local callers to one load; does not coordinate across instances.
  2. Cross-instance: short lock `SET lock:<key> <token> NX PX <ttl>`, loser serves stale or waits/polls with jittered backoff;
     release with a compare-and-delete Lua script (checks token). Not Redlock; single-node lock for a cache is fine, a
     lost lock only causes one extra load.
  3. **Probabilistic early expiration (XFetch)**, Vattani/Chierichetti/Lowenstein, PVLDB 2015 (formula from memory, UNVERIFIED
     by fetch): store the value with `delta` (measured recompute time) and expiry `exp`. On read recompute early if
     `now - delta * beta * ln(rand()) >= exp`, with `beta = 1` default (`beta > 1` favours earlier recompute). `ln(rand())` is
     negative, so the shift is positive. No locks, optimal in the paper's sense, stateless per reader. Store `{value, delta, exp}`
     in one hash or encoded value; one round trip.
  Template ships (1)+(3) as the default, (2) optional.
- **Key naming + versioning:** `<service>:<schema-version>:<entity>:<id>[:<variant>]`, e.g. `billing:v3:invoice:1234`. Bump the
  version segment on any serialised-shape change, so old and new binaries coexist during rollout and no flush is needed.
  Hash-tag `{id}` only if Cluster multi-key ops are needed (Cluster is out of scope for the template). Keys <= ~200 bytes, values
  small (<~100 KB), no `KEYS` (denied by ACL); use `SCAN` with COUNT, `UNLINK` instead of `DEL` for big values.
  Namespace = ACL `~service:*` so a bug cannot cross-poison.
- Serialisation: a versioned envelope; never trust cached bytes as code (no pickle).

## 7. Client best practices

Common rules: connection timeout 1-2 s, read/write timeout 100-500 ms for a cache (a slow cache is worse than a miss);
bounded pool; retries only for idempotent reads (GET) with capped exponential backoff + full jitter, 1-2 attempts; never retry
non-idempotent writes blindly (INCR, LPUSH); a TTL on every key; TLS with server verification; credentials from files;
health-check idle connections; metrics on hit/miss/timeouts; fail open (treat errors as a miss). RESP3: gives push messages
(client-side caching / invalidation) and typed replies; enable it explicitly (`protocol 3`) only if the app needs those, else
RESP2 is fine. Server-side client-side-caching tracking is a Valkey/Redis feature; node-redis/go-redis say it needs RESP3 (fetched).

| Lang | Library (recommendation) | Settings |
|---|---|---|
| Go | `github.com/redis/go-redis/v9` (needs go 1.26 at fetch time; fetched README does not mention Valkey: UNVERIFIED compatibility, though protocol-compatible; alternative `valkey-io/valkey-go`, UNVERIFIED) | `Options{DialTimeout, ReadTimeout, WriteTimeout, PoolSize, MinIdleConns, MaxRetries, MinRetryBackoff, MaxRetryBackoff, ContextTimeoutEnabled: true, Protocol: 3, TLSConfig}`; defaults not fetched (UNVERIFIED), set all explicitly; always pass a `context` with deadline |
| Rust | `fred` (Valkey+Redis, RESP2/3, rustls, round-robin pool, Apache-2.0/MIT; fetched) preferred; `redis-rs` is the alternative (not fetched, UNVERIFIED) | `connection_timeout`, TLS via `enable-rustls` (rustls, avoids OpenSSL), pool size explicit, reconnect policy with backoff; wrap every call in `tokio::time::timeout` |
| Python | `redis-py` (fetched defaults: `socket_timeout` 5 s, `socket_connect_timeout` 5 s, `health_check_interval` 0, `retry_on_timeout` False, `ssl_check_hostname` True) | set `socket_timeout=0.25`, `socket_connect_timeout=1`, `health_check_interval=30`, `retry=Retry(ExponentialBackoff(), 2)`, `max_connections` bounded (default None = unbounded), `protocol=3` if needed, `rediss://` |
| Node | `redis` (node-redis v5; has `createClientPool`, fetched) for new code; `ioredis` still widely used, status UNVERIFIED | `socket.connectTimeout`, `socket.reconnectStrategy` (capped backoff + jitter; default not fetched), bounded offline queue (`disableOfflineQueue`/`commandsQueueMaxLength`; option names UNVERIFIED), `RESP: 3` only if needed; attach `error` listener (unhandled `error` event crashes the process) |

## 8. Lint / format / static analysis

1. **Config validation (the real way).** `valkey-server --test-memory` is a RAM test; the usage text (verified in the pinned
   image) lists only `--test-memory`, `--check-system`, `-v`, `-h`. There is **no dry-run flag**. What works (verified):
   `valkey-server /path/valkey.conf` with a bad line prints `*** FATAL CONFIG FILE ERROR (Version 9.2.1) *** ... at line 2
   >>> 'bogus-directive 1' Bad directive or wrong number of arguments` and exits non-zero before listening. So:
   - Gate A (parse): start the pinned image with the real conf, assert the server reaches "Ready to accept connections"
     (or, for a fast hermetic check, add `--port 0` to see "Configured to not listen anywhere, exiting" which proves the file
     parsed; observed with a valid file, note it exits non-zero as well, so grep the log, do not trust the exit code).
   - Gate B (effective values): start for real on a tmp network, then `CONFIG GET maxmemory maxmemory-policy save appendonly
     protected-mode port tls-port aclfile enable-debug-command ...` and compare to an expected-values file; `ACL LIST` /
     `ACL GETUSER default` must show `off`; `ACL WHOAMI`; `COMMAND`-level proof: an `app` user's `FLUSHALL`, `KEYS *`,
     `CONFIG GET *`, `DEBUG SLEEP 0` must return `NOPERM`, and an unauthenticated PING must return `NOAUTH`/refused.
   - Gate C: `ACL LOAD` of the aclfile (valkey-cli) so a bad ACL line is caught; or the startup itself fails on a bad aclfile.
   - Watch `rename-command ""` etc: banned by lint (grep) in favour of ACL.
2. **Lua** (only if scripts ship, e.g. compare-and-delete lock release): `luacheck` with `.luacheckrc` setting `std = "lua51"`
   (Valkey/Redis embed Lua 5.1; UNVERIFIED version, check `INFO` / docs) and `globals = {"redis","KEYS","ARGV","cjson","cmsgpack","bit","struct"}`;
   pin luacheck by version in a container (not fetched: UNVERIFIED version). Plus a behavioural test: `SCRIPT LOAD` + `EVALSHA`
   against the real container with `redis.call` error cases, and a rule that scripts only touch `KEYS[]` (cluster-safe).
   If no scripts ship, the module ships no Lua and the lint is skipped; do not carry dead gates.
3. **YAML/compose:** `docker compose config -q`, `yamllint`, `hadolint` only if a Dockerfile exists (prefer none: use the
   official image). `shellcheck` on `scripts/*.sh` and bootstrap (db-postgres ones are shell).
4. **Prom rules:** `promtool check rules` + `promtool test rules` (pinned as db-postgres).
5. **Secrets:** gitleaks pinned (repo already has this standard), grep that no `requirepass`/`masterauth` literal exists in conf.
6. **Image pin check:** copy `db-pin-check.sh` logic (index digest, no `latest`, staleness) with a `cache-pin-check.sh`.

## 9. Testing strategy

| Tier | What | Hermetic in CI? |
|---|---|---|
| Unit | pure functions of the reference wrapper: TTL jitter bounds, XFetch decision (deterministic RNG), key builder/versioning | yes |
| Integration | real `valkey/valkey` container: ACL denials (NOPERM matrix), TLS-only (plain connection refused), eviction under `maxmemory` fill (key count stable, `evicted_keys > 0`), `noeviction` negative control, persistence-off (restart => empty) and durable overlay (restart => data), exporter scrape contains `required-metrics.txt` | yes (Docker in CI) |
| Contract | wrapper behaviour against both RESP2 and RESP3 for each language client | yes |
| Failure injection | kill container mid-request (client times out within budget and falls through as a miss), `DEBUG SLEEP`-style slowness via a TCP proxy (toxiproxy is UNVERIFIED), stampede test: 1000 concurrent misses on one key cause <= N loads | yes (< 2 min budget needs care) |
| Alerts | `promtool test rules` | yes |

## 10. Papers and standards

- Vattani, Chierichetti, Lowenstein, "Optimal Probabilistic Cache Stampede Prevention", PVLDB 8(8), 2015: XFetch; implement as default early-refresh.
- Redis/Valkey security docs (fetched Valkey version): trusted-network model, ACL over requirepass, TLS, never expose to the internet.
- CIS Benchmark: none found for Redis/Valkey (search returned nothing; UNVERIFIED in WorkBench). Do not claim CIS compliance. Use
  the CIS Docker Benchmark (generic) for the container flags (non-root, read-only rootfs, caps dropped) as a cross-reference, UNVERIFIED version.
- OWASP Docker/Cache guidance, NSA/CISA Kubernetes hardening: n/a here; the k8s variant belongs to `infra-kubernetes`.
- Valkey LRU/LFU doc: policy choice and monitoring hits/misses before tuning.

## 11. Proposed module layout (every file: gate, and mutation that turns it RED)

```
prod-new/modules/cache-redis/
  module.json                       gate: modules-manifest check (id, unit_kind=cache, path redis)   mut: change unit_kind -> RED
  scripts/ (placement root)
    cache-pin-check.sh              gate itself; selftest below
    cache-conf-check.sh             static: parses valkey.conf + users.acl    (see below)
    cache-runtime-check.sh          Gate A/B/C on the real container (CONFIG GET matrix, NOPERM matrix)
    cache-scrape-test.sh            exporter scrape vs required-metrics.txt
    cache-ci-wired.sh               greps CI for the above gates
    tests/*-selftest.sh             each applies its mutation and expects non-zero
  redis/
    image.lock                      cache-pin-check.sh        mut: tag w/o digest, `latest`, per-platform digest, verified_utc 400 d old
    compose.yml                     cache-conf-check + `compose config -q`  mut: add `ports: "0.0.0.0:6379:6379"`; drop healthcheck; drop cap_drop; plaintext secret in env
    compose.durable.yml             runtime check (restart keeps data)  mut: appendonly no -> restart test RED
    compose.observability.yml       parity-check.sh           mut: exporter tag differs from observability/image.lock
    conf/valkey.conf                runtime Gate A/B          mut: `bogus-directive` (parse FATAL), `port 6379` plain, `maxmemory 0`, policy noeviction, protected-mode no
    conf/users.acl.example          static ACL lint + runtime NOPERM matrix  mut: `user default on nopass`, drop `-@dangerous` from app
    secrets/*.example, secrets/.gitignore   secret scan + conf-check (no real secret tracked)  mut: commit a non-.example password file
    bootstrap/tls-init.sh           TLS runtime test (plain refused, TLS ok, bad CA refused)   mut: skip `port 0`
    bootstrap/README.md, README.md  docs-link check (module id vs engine note present)   mut: remove Valkey note
    clients/{go,rust,python,node}/  per-language unit tests + lint        mut: remove TTL jitter / XFetch sign flip -> unit RED
    lua/*.lua + .luacheckrc         luacheck (only if present)         mut: undefined global
    observability/image.lock        parity-check.sh
    observability/required-metrics.txt  scrape test               mut: add a fake metric name
    observability/exporter-allowlist.txt allowlist check          mut: add --skip-tls-verification
    observability/alerts/redis.rules.yml + .rules.test.yml  promtool check+test  mut: change a threshold / drop a `for:` so the test no longer fires
    observability/RUNBOOK.md        runbook-sections check (alert name -> runbook anchor)   mut: rename an alert
```

## 12. NOT provable locally

- Managed services (ElastiCache/Memorystore/Azure; ElastiCache for Valkey) behaviour, IAM auth, and their parameter-group names.
- Real network TLS chain / certificate rotation against a corporate CA; hostname verification in prod DNS.
- Host kernel settings (`vm.overcommit_memory`, THP, `somaxconn`): `--check-system` showed a THP warning on the Docker Desktop VM,
  which says nothing about prod hosts.
- Cluster/Sentinel failover and replication lag (template is single-node; HA is a later module variant).
- Latency SLOs under production load; capacity sizing; eviction hit-ratio tuning on real traffic.
- Docker Hub provenance/attestation for the image (UNVERIFIED that `valkey/valkey` publishes SLSA/cosign attestations).
- Legal reading of AGPL/SSPL for a specific adopter.

## 13. What I ran

`docker pull valkey/valkey:9.2.1-alpine` (digest above); `valkey-server --help`/`--version` (9.2.1, jemalloc 5.3.0); bad-conf start
(FATAL CONFIG FILE ERROR at the bad line); valid-conf with `--port 0` (parsed, then "Configured to not listen anywhere, exiting");
`--check-system` (THP warning). The ~25 MB image was left on the host (below the 500 MB removal threshold).
