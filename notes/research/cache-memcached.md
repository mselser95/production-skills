# Research: cache-memcached (unit `memcached`, kind cache, language memcached)

Date 2026-12-04. Shape copied from db-postgres on origin/master (module.json with `units`, `placement`, `image.lock`
line-oriented `key = value`, `observability/` with exporter, required-metrics.txt, alerts + promtool tests, RUNBOOK.md,
`scripts/*-check.sh` + `scripts/tests/*-selftest.sh`).

## 1. Sources (fetched unless marked)

| Source | Took |
|---|---|
| https://github.com/memcached/memcached/wiki/ReleaseNotes | latest release 1.6.46 dated 2026-11-28 (page does not label "stable") |
| https://hub.docker.com/_/memcached | tags `1.6.46`, `1.6.46-alpine`, `1.6.46-alpine3.25`; arches amd64, arm64v8, arm32, i386, ppc64le, riscv64, s390x |
| `docker run memcached:1.6.46-alpine memcached -h` (amd64) | authoritative flag list and defaults (below); image user `memcache` uid 11211, ENTRYPOINT `docker-entrypoint.sh`, CMD `memcached` |
| https://docs.memcached.org/protocols/meta/ | meta commands; "binary protocol is deprecated"; N/R/W/X/Z stampede flags; q/k/O/b pipelining flags |
| https://raw.githubusercontent.com/memcached/memcached/master/doc/protocol.txt (line 84) | "Meta commands incorporate most features available in the binary protocol" |
| https://docs.memcached.org/features/tls/ | `-Z`, `ssl_chain_cert`, `ssl_key`, `ssl_verify_mode` (0 none,1 request,2 require,3 once), `ssl_ca_cert`, `ssl_ciphers`, `ssl_wbuf_size`; needs `--enable-tls`, OpenSSL >= 1.1.1 |
| https://docs.memcached.org/serverguide/configuring/ | `-m` is not a global limit; `-c` default 1024; `-t` default 4, never 80+; UDP off since 1.5.6, `-U 0`; do not expose to internet; SASL "should not be totally trusted"; `-s` unix socket disables TCP+UDP; watch `listen_disabled_num` |
| https://www.usenix.org/system/files/conference/nsdi13/nsdi13-final170_update.pdf (pdftotext) | leases (64-bit token, one token per key per 10 s; peak DB rate 17K/s without leases), Gutter (~1% of cluster, short TTL), see section 8 |
| https://github.com/prometheus/memcached_exporter + exporter.go (metric names grep) | latest release v0.18.0 (2026-10-22), port 9150, flags, metric names |
| gh/npm/crates/PyPI APIs | client versions, section 5 |

UNVERIFIED (fetch failed or page empty): docs.memcached.org authentication page (404), SASL wiki pages (index only),
ReleaseNotes for 1.5.6 (no text), exact release-note text for the UDP default change (only the configuring page confirms it),
mcrouter docs, ketama spec, exporter `metrics.md` (names taken from source grep, labels not read), Jepsen (none exists for memcached),
CIS benchmark (none exists for memcached), client timeout defaults other than gomemcache.

## 2. Pinned versions

- memcached 1.6.46 (2026-11-28). Memcached has no LTS; 1.6.x is the only maintained line. Policy: track the latest 1.6.x patch, bump by PR, because the
  support window is "latest release only" (no official EOL page found: UNVERIFIED).
- Image: `docker.io/library/memcached:1.6.46-alpine` (alpine 3.25 base). Index digest (fetched via `docker buildx imagetools inspect`):
  `sha256:c69e64741ab52b79f10f6a616207b90b4f9e7d2197f7a542a4bf388d3498ae84`
  amd64 manifest `sha256:4c944bcaa0bb9b3462be90c840be51e2beba0c92a3626b251d2a1c263540f3a2`, arm64 `sha256:084fb554292d1447bc2c68b80c2331b98834514f56c866bc21a61be3c2ee376d`.
  Gate must pin the INDEX digest, same rule as db-postgres. Note: a plain `docker pull` of this tag on arm64 failed once ("no matching manifest")
  although the index lists arm64; the image was published 2026-12-04T22:59Z, so a fresh tag may lag on some mirrors. The selftest should retry once, not weaken the pin.
- Does the official alpine image build with TLS? The `-h` output lists `ssl_*` options and `-Z`, so yes (verified by help text; a live TLS handshake was NOT run).
- Exporter: `quay.io/prometheus/memcached-exporter:v0.18.0`, index digest `sha256:1458b31d4cae1a6618e85c8d31ecc49c4ebdcee3c8530be8d80d93e8792c4a58` (fetched).
- promtool: reuse the pin db-postgres already uses for its rule tests (not re-resolved here).
- Clients (npm/crates/PyPI/GitHub, fetched): pymemcache 4.0.0; memjs 1.3.2; memcache-plus 0.3.1; Rust `memcache` 0.21.0 (updated 2026-08-22),
  `memcache-async` 0.10.1; gomemcache has no releases/tags, pinned by pseudo-version, last push 2026-07-12.

## 3. Secure defaults

Defaults from `memcached -h`: `-l` INADDR_ANY (all interfaces!), `-U` 0 (UDP off), `-m` 64, `-c` 1024, `-t` 4, `-B` auto-negotiate, `-I` default item size 1m (value not printed in the help lines I grepped: UNVERIFIED), `-a` 700 for unix sockets.

1. **Bind.** Default listens on every interface. Template: `-l 0.0.0.0` only inside a compose network that is `internal: true`; publish NO host port (or publish `127.0.0.1:11211:11211`). On k8s: ClusterIP + NetworkPolicy. Gate: compose must not contain a `ports:` entry that is not `127.0.0.1`-prefixed.
2. **UDP.** Always pass `-U 0` explicitly even though it is the default since 1.5.6: defence against an old image or `modern`/`no_modern` drift. Background: the Feb 2018 memcached-reflection DDoS (about 51,000x amplification, 1.35 Tbps against GitHub) used exposed UDP/11211. Source for the 2018 figures is from memory: UNVERIFIED. Gate: grep `-U 0`; mutation: remove it, RED. Runtime check: `stats settings` shows `udpport 0`.
3. **Auth.** Two options, both weak: SASL (`-S`, needs a build with SASL and a SASL DB; plaintext mechanisms unless layered on TLS; the docs say it "should not be totally trusted") and the EXPERIMENTAL ASCII auth file (`-Y <file>`, `user:password` lines, ASCII protocol only, sent in clear). Position: memcached has no real auth story. The security boundary is the network (internal network, NetworkPolicy, mTLS). If auth is wanted, use `-Z` with `ssl_verify_mode=2` (client certificate required) as the identity, and treat `-Y`/SASL as defence in depth only over TLS. SASL also forces the binary protocol (deprecated); that is a reason not to adopt it. (The SASL-needs-binary claim is from memory: UNVERIFIED.) Never put a password in the command line; mount the `-Y` file as a secret file (compose `secrets:`), chmod 0400.
4. **TLS.** `-Z -o ssl_chain_cert=/run/secrets/mc_cert.pem,ssl_key=/run/secrets/mc_key.pem,ssl_ca_cert=/run/secrets/mc_ca.pem,ssl_verify_mode=2,ssl_min_version=tlsv1.2`. `ssl_min_version` default is tlsv1.2 (from `-h`); set it explicitly so the gate can check it. `ssl_ciphers` optional. Options are `-o` comma lists. TLS costs CPU; `ssl_session_cache` and `ssl_kernel_tls` exist (from `-h`). Dev mode (compose default) may run plaintext on the internal network; the `prod` overlay must set `-Z`. A tls-init script (copy db-postgres `tls-init.sh`) generates a throwaway CA for local tests only.
5. **Least privilege.** Image already runs as `memcache` uid 11211. Compose: `read_only: true`, `cap_drop: [ALL]`, `security_opt: [no-new-privileges:true]`, `tmpfs: /tmp`, `pids_limit`, `mem_limit` tied to `-m` (below). No volume: memcached is not durable.
6. **Dangerous commands.** `flush_all`, `stats cachedump`/`lru_crawler metadump`, `shutdown` (needs `-A`, off by default: from memory, UNVERIFIED) and `watch` are open to any client that can connect; another reason the network is the boundary. Do not pass `-A`.
7. **Sizing.** `-m` caps ITEM memory only; the process also uses hash table, per-connection buffers, thread buffers, slab overhead. Set the container limit at `-m` x 1.25 + 64 MB headroom (rule of thumb, UNVERIFIED as an official number). `-c` should exceed (client pods x pool size) with 2x headroom; `listen_disabled_num` must stay 0. `-t` 4 default; never exceed core count. `-I` sets max item size (default 1 MB); raising it wastes slab pages, so the template keeps the default and the gate pins a documented value. `-m` below 64 still uses about 64 (docs).
8. **Supply chain.** Image by index digest; exporter by digest; client libs pinned by lockfile with a minimum release age (the monorepo-root policy), memcached itself is built from source by the official image (no provenance attestation was checked: UNVERIFIED).

## 4. Operability

- **Health.** Compose healthcheck without a shell client: alpine image has no `nc` guaranteed (busybox `nc` exists); use `printf 'version\r\n' | nc -w1 127.0.0.1 11211 | grep -q '^VERSION'`. With TLS on, a plain nc fails; use the exporter's `memcached_up == 1` as readiness and a `openssl s_client` based check for liveness in the TLS overlay. Probe with `mn` (meta no-op, replies `MN`) as a cheaper protocol-level check (from the meta docs).
- **Exporter.** `memcached_exporter` v0.18.0, scrape `:9150/metrics`, `--memcached.address=memcached:11211`, `--memcached.tls.*` when TLS, `--web.config.file` for exporter TLS/basic auth, `--no-collector.slab` to drop high-cardinality `memcached_slab_*` series (recommended default in the template).
- **Metrics that matter** (names from exporter.go grep; labels UNVERIFIED, read them before writing PromQL):
  1. `memcached_up` (0 for 2 m: page).
  2. Hit ratio: `memcached_commands_total{command="get",status="hit"}` over hit+miss. Warn < 80 % for 30 m only when traffic > N req/s (a cold cache is not an incident). Threshold is a convention, not from a source.
  3. `memcached_items_evicted_total` rate > 0 sustained: capacity pressure. Use `memcached_items_evicted_unfetched_total` and `items_evicted_active_total` (evicting items that were hot) to separate healthy churn from damage. Page only if active evictions > 0 for 15 m.
  4. `memcached_current_bytes / memcached_limit_bytes` > 0.9 is normal for a cache (it fills); alert only combined with evictions.
  5. `memcached_current_connections / memcached_max_connections` > 0.8.
  6. `memcached_connections_rejected_total` rate > 0 (any), and `memcached_connections_listener_disabled_total` rate > 0 (hit `-c`).
  7. `memcached_item_no_memory_total` / `memcached_items_outofmemory_total` rate > 0: sets failing.
  8. `memcached_item_too_large_total` rate > 0: clients exceed `-I`.
  9. `memcached_commands_total{status="..."}` for `set` failures, and `memcached_accepting_connections == 0`.
  10. `memcached_process_*_cpu_seconds_total` for saturation.
  `required-metrics.txt` should list the names the alerts reference; `parity-check.sh` compares it with the rules (copy db-postgres design). A scrape test (`db-scrape-test.sh` analogue) starts memcached + exporter and curls `memcached_up 1`.
- **Alert rules + promtool tests.** `observability/alerts/memcached.rules.yml` + `.rules.test.yml`; each rule gets one firing and one non-firing test case (mutation: change threshold, test goes RED).
- **Durability.** None by design (RAM only). Restart = cold cache; the RUNBOOK documents stampede risk on restart and the lease/`N`-flag mitigation. No backup/restore. Optional extstore (flash) exists (exporter has `extstore_*` metrics) but is out of scope.
- **Capacity.** `-m`, `-c`, `-t`, `-I`; slab rebalancing (`slab_reassign`, `slab_automove`) are defaults-on in 1.6 (UNVERIFIED which). Growth: add nodes, with client-side consistent hashing (section 7); resharding loses a share of keys by design.

## 5. Client best practices

Protocol: new clients should speak the **meta protocol** (`mg/ms/md/ma/mn`), which has stampede protection (vivify `N`, recache `R`, win/lose `W`/`Z`, stale `X`), opaque `O`, base64 keys `b` (binary-safe keys), quiet `q` pipelining and `k`. The binary protocol is deprecated (docs) and `-B auto` still negotiates it; set `-B ascii` in the template so nothing can use it (ascii carries text + meta). Mutation: drop `-B ascii`, gate RED. Caveat: any binary-protocol-only client (and SASL, per above) will fail; this is intended.

Universal rules: set connect, read AND write timeouts (cache calls must fail fast, tens of ms, far below request deadline); treat every error and miss as "go to the source" (fail open); never retry sets blindly with backoff beyond one attempt; keys <= 250 bytes, no whitespace/control chars (or use meta `b` base64); values <= `-I`; include a version prefix in keys (`app:v3:user:42`) to invalidate by deploy; always set a TTL with jitter; no cache-as-database. Idempotency: sets and deletes are idempotent; `incr` is not (do not retry it blindly). CAS (`gets`/`cas`, or meta `C`) for read-modify-write.

| Lang | Library | Timeouts | Pool | Meta support |
|---|---|---|---|---|
| Go | `github.com/bradfitz/gomemcache/memcache` (no tags; pseudo-version; active, last push 2026-07-12) | `Client.Timeout` default 100 ms (from memory, UNVERIFIED), `DialContext` hook for connect timeout and TLS | `MaxIdleConns` default 2 (low: raise to expected concurrency); built-in ketama-less CRC32 `ServerList` (`SetServers`, `ServerSelector` interface to replace) | NO meta commands (a grep for "meta" found nothing relevant); text protocol only. Alternative: a meta-capable Go client, none vetted here: UNVERIFIED. Template wraps gomemcache behind a narrow port and documents the gap. |
| Rust | `memcache` 0.21.0 (sync, binary + ascii, sets timeouts via URL params) or `memcache-async` 0.10.1 (ascii over any AsyncRead/Write, fits tokio via compat) | per-connection read/write timeout | `memcache` has an r2d2-style pool via the `r2d2-memcache` crate (UNVERIFIED); async crate: bring `deadpool`/`bb8` | Not verified for either: UNVERIFIED. Recommend `memcache-async` or a small meta wrapper tested against the real container. |
| Python | `pymemcache` 4.0.0 (Pinterest, active, last push 2026-10-11) | `connect_timeout`, `timeout`, `no_delay=True`; `ignore_exc=True` for fail-open | `PooledClient` (thread-safe, `max_pool_size`); `HashClient` for multi-node consistent hashing (`use_pooling=True`, `dead_timeout`, `retry_attempts`) | text protocol only; no meta (UNVERIFIED for 4.0.0: README not read). TLS via `tls_context`. |
| Node | `memjs` 1.3.2 (binary + SASL, so incompatible with `-B ascii`) ; `memcache-plus` 0.3.1 (ascii, low activity) | `timeout`, `retries` options | one socket per server | Neither verified for meta: UNVERIFIED. Recommendation: choose by testing against `-B ascii`; if none is acceptable, keep `-B auto` for Node-only stacks and document the exception. |

Honest gap: of the four ecosystems I could not verify one maintained client with first-class meta-protocol support. The template therefore ships a thin `Cache` port per language (get/set/delete with TTL, single-flight on top) and an integration test against the real container, so the client can be swapped when a meta client matures.

## 6. Lint / format / static analysis

- **Startup flags check** (`scripts/mc-flags-check.sh`, the "startup flags" gate): parse the `command:` of the compose service and the k8s args; require `-U 0`, `-B ascii`, `-m`, `-c`, `-t`, `-I` present; `-l` not absent in prod overlay unless internal; `-Z` + `ssl_verify_mode=2` + `ssl_min_version` in the `prod` overlay; `-A` absent; `-vv` absent in prod (logs every request). Then run `docker run --rm <pinned image> memcached <flags> -h`-style dry parse? memcached has no `-t`-config-test mode (nothing like `nats-server -t`); instead the selftest boots the container, waits healthy, and checks `stats settings`.
- **Runtime verification** (`scripts/mc-settings-live.sh`): `printf 'stats settings\r\nquit\r\n' | nc 127.0.0.1 11211` and compare to expected: `maxbytes` == `-m` x 1048576, `maxconns` == `-c`, `udpport 0`, `num_threads`, `item_size_max`, `binding_protocol` (expect `ascii`), `ssl_enabled`/TLS keys (key names UNVERIFIED: print the full output once in the build and copy exact names). `stats` gives `limit_maxbytes`, `listen_disabled_num`. Mutation: change `-m`, compare RED.
- **Compose/YAML:** `docker compose config -q`, yamllint (reuse existing repo pin), hadolint only if a Dockerfile exists (none needed).
- **Shell:** shellcheck + shfmt for scripts (reuse the pins db-postgres uses).
- **Alerts:** `promtool check rules` and `promtool test rules` (container).
- **Image pin:** `mc-pin-check.sh` + `mc-pin-verify-live.sh` (copy db-pin-check: index digest only, never `latest`).
- **Secrets:** gitleaks over the unit (secrets are `.example` files only).

## 7. Consistent hashing and mcrouter

- Memcached servers do not know about each other. Distribution is the client's job. Naive `hash % N` remaps almost all keys when N changes; **ketama** (consistent hash ring with many virtual points per server, weights) remaps about 1/N. Clients: pymemcache `HashClient` implements a hash ring (UNVERIFIED which algorithm); gomemcache default is simple CRC32 modulo (`ServerList`), NOT ketama (from memory: UNVERIFIED), so Go needs a custom `ServerSelector`. Template decision: all clients share one ring definition (same node list order, same hash, same weights) read from one env var `MEMCACHED_SERVERS`; document that clients in different languages MUST agree or they will miss each other's keys. Cross-language caches should either share keys only within one language or go through mcrouter.
- **mcrouter** (Facebook/Meta, https://github.com/facebook/mcrouter, UNVERIFIED: not fetched) is a memcached-protocol proxy providing consistent hashing, replication, failover pools (gutter), prefix routing, and shadowing; it moves ring logic out of clients, so every language sees one endpoint. Native alternative: memcached's built-in **proxy** (`-o proxy_config=routelib`, from `-h` output; docs at https://memcached.org/proxy, not fetched). Recommendation for the template: single node by default; document a multi-node profile with the built-in proxy as an opt-in later; do not ship mcrouter (heavy, build-from-source).

## 8. Papers and standards

- **"Scaling Memcache at Facebook", NSDI 2013** (fetched, pdftotext). Adopt:
  - **Leases** (stale sets + thundering herds): on a miss the server returns a 64-bit token; the set must present it; a delete invalidates the token, so a late stale set is refused; the server hands out a token at most once per 10 s per key, others wait/retry. Paper: peak DB query rate 17K/s without leases (the with-leases number was cut off in my extraction: UNVERIFIED). Adopt in the template as the meta-protocol equivalent: miss path uses `mg key N30 v c` (vivify), the winner (`W`) fills with `ms key C<cas>`; losers (`Z`) wait a few ms with jitter or serve stale (`X`); deletes use `md key I T30` (mark stale) so readers can serve stale while one refreshes. Implemented as a single-flight helper in the per-language cache port; clients without meta get in-process single-flight (per-key mutex) plus TTL jitter as the fallback.
  - **Gutter pool** (about 1% of the cluster; on a failed node, clients query a small gutter pool with short-TTL entries rather than hammering the DB): adopt as a documented profile only (needs 2+ nodes); not in the single-node default. Short TTL is the point.
  - **Regional invalidation** (mcsqueal tails the DB commit log and broadcasts deletes; invalidate, do not update): adopt the principle in the README: after a DB write, DELETE the key (or `md I`), do not SET it; never write the cache from the write path with an unfenced value. No pipeline shipped.
  - Others (regional pools, cold-cluster warmup, UDP for gets) NOT adopted: UDP is explicitly rejected (section 3).
- **Memcached meta protocol spec** (above): the client contract.
- **CIS / Jepsen:** no CIS benchmark and no Jepsen analysis for memcached exist as far as I know (UNVERIFIED). Closest standards: OWASP Docker Security cheat sheet (drop caps, read-only fs, non-root) and NIST SP 800-190 container guide (both from memory: UNVERIFIED), reflected in section 3.5.
- **2018 memcached UDP reflection advisories** (Cloudflare, US-CERT TA14-017A for amplification generally, from memory: UNVERIFIED): justification for `-U 0`.

## 9. Testing strategy

- Unit (hermetic): the per-language cache port with a fake memcached (an in-memory dict, or a TCP stub speaking meta). Tests: miss path single-flight (N concurrent misses = 1 origin call), TTL jitter bounds, fail-open on timeout, key validation (>250 bytes, whitespace rejected), stale-serve.
- Integration (container, hermetic with docker, no network): real `memcached:1.6.46-alpine@digest`; set/get/delete, meta `mg N` win/lose race with two clients, `md I` stale flow, eviction under `-m 1` pressure with a flood, `-c` exhaustion (open > `-c` sockets, observe `listen_disabled_num`), UDP port closed (`nc -u` gets nothing), `stats settings` equals the config, TLS profile with a throwaway CA incl. a client without a cert being refused (`ssl_verify_mode=2`).
- Contract: client-library matrix test: each language's port runs the same scenario file against the container (key prefix, TTL, large value near `-I`, value over `-I` fails cleanly).
- Failure injection: `docker kill`/`stop` memcached mid-test (client must fail open within timeout, then recover); `docker pause` (hang: read timeout fires); `tc`-free latency via a tiny TCP delay proxy in the test.
- Exporter scrape test and promtool tests: hermetic.

## 10. Proposed module layout (gate / mutation to RED)

`prod-new/modules/cache-memcached/`

| File | Gate | Mutation that turns it RED |
|---|---|---|
| `module.json` (id cache-memcached, unit `memcached`, kind cache, language memcached, placement `memcached/**`, `scripts/**`) | module schema / wiring check | change unit id or path |
| `memcached/image.lock` (image + exporter, index digests) | `mc-pin-check.sh` | tag `latest`, or a per-platform digest |
| `memcached/compose.yml` (memcached service, healthcheck, secrets, internal network, `read_only`, cap_drop, `-U 0 -B ascii -m -c -t -I`) | `mc-flags-check.sh`, `docker compose config -q`, `mc-ci-wired.sh` | delete `-U 0`; add a `0.0.0.0:11211:11211` port; remove `read_only` |
| `memcached/compose.tls.yml` (`-Z`, ssl_* options, cert secrets) | `mc-flags-check.sh --prod` + TLS integration test | drop `ssl_verify_mode=2`; set `ssl_min_version=tlsv1` |
| `memcached/compose.observability.yml` (exporter by digest, `--no-collector.slab`) | `mc-scrape-test.sh` | wrong `--memcached.address`: `memcached_up` absent |
| `memcached/conf/memcached.flags` (single source of the flag list, compose reads it) | `mc-flags-check.sh`, `mc-settings-live.sh` | change `-m` vs compose `mem_limit` mismatch |
| `memcached/observability/alerts/memcached.rules.yml` + `.rules.test.yml` | `promtool check rules` + `test rules` | alter a threshold or expr; test goes RED |
| `memcached/observability/required-metrics.txt`, `parity-check.sh` | parity check against rules and exporter output | reference a metric not in the list |
| `memcached/observability/RUNBOOK.md` (restart = cold cache, stampede, evictions, rejected conns) | doc-link check: each alert annotation `runbook` anchor exists | rename a heading |
| `memcached/secrets/*.example`, `.gitignore`, `.env.example` | gitleaks, `secrets-gitignore` check | commit a real-looking key |
| `memcached/bootstrap/tls-init.sh` (throwaway CA, dev only) | TLS integration test; shellcheck | issue cert with wrong SAN: client handshake fails |
| `memcached/README.md` (when memcached vs redis, section 11) | docs-lint | remove required section |
| `scripts/mc-pin-check.sh`, `mc-pin-verify-live.sh`, `mc-flags-check.sh`, `mc-settings-live.sh`, `mc-scrape-test.sh`, `mc-ci-wired.sh` | each has a selftest | selftests below |
| `scripts/tests/mc-*-selftest.sh` | CI runs them; each applies mutations above and expects non-zero | if the check always exits 0, the selftest goes RED |
| Per-language `Cache` port snippets in the service modules (not in this module) | language unit tests | out of scope here; flag to wiring task |

## 11. README paragraph: memcached or Redis

Choose memcached when the workload is a pure, disposable cache of opaque values: simple get/set/delete with TTL, high fan-out, many cores (multi-threaded, so one node uses a whole machine), predictable memory (slab allocator, fixed `-m`), and nothing in it must survive a restart or be shared as data. Choose Redis (cache-redis) when you need data structures (sets, sorted sets, streams), atomic scripts, pub/sub, persistence, replication with failover, or ACL-based auth: memcached has none of these and its only built-in security is the network boundary plus TLS. If the cache is the only copy of anything, it is not a cache: use a database.

## 12. NOT provable locally

- Behaviour and cost under real production load, real eviction mix, real NIC/TLS CPU overhead (local run proves function, not capacity).
- Multi-node ring behaviour with real network partitions, cross-AZ latency, mcrouter / proxy failover (can emulate with 2-3 containers, not a real partition).
- Cloud network exposure: security groups, public IP scans, the UDP reflection exposure (local test only proves port closed in the container).
- Managed memcached (e.g. a cloud provider's service): different flags, no `-Z` control, different auth.
- Exact client behaviour of libraries I could not read (Node, Rust meta support, Go default timeouts): requires reading each README/source, flagged UNVERIFIED above.
- Image provenance/SBOM for the official image (not checked).
