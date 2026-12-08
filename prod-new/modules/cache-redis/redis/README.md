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
| `conf/users.acl.example` | `user default off`, `app` (own prefix, `-@dangerous`, may call the two guard functions by name), `monitor` (read-only), `loader` (loads the guard library), `admin` (break-glass) |
| `conf/functions/cacheguards.lua` | the two reviewed server-side functions, `fill_if_lease` and `put_if_newer` (see "Guarded writes") |
| `bootstrap/` | `tls-init.sh` (TEST certificates), `gen-acl.sh` (hashes the password files into `users.acl`), `load-functions.sh` (the `functions` sidecar's loop) |
| `CLIENT.md` | what a service does on this store for each cache-patterns contract: commands, guarantees, errors, connection settings, metrics |
| `observability/` | `required-metrics.txt`, `alerts/` + promtool tests, `RUNBOOK.md`, `exporter-allowlist.txt`, `image.lock` |

Quick start (test secrets): `bash bootstrap/tls-init.sh && bash bootstrap/gen-acl.sh && docker compose up -d`.
Production: certificates from your CA, password files from your secret store, `gen-acl.sh` to render the ACL.

## Security model

- **Linux: set `CACHE_UID` and `CACHE_GID` to the uid/gid that owns the generated secret files** (`CACHE_UID=$(id -u) CACHE_GID=$(id -g) docker compose up -d`). The secrets are 0600; the default 999 (valkey) / 65534 (exporter) cannot read them and the server aborts with "Error loading ACLs ... Permission denied". The same two variables apply to the exporter, which therefore reads its copy of `monitor_password` and `tls_ca` as the same uid. Docker Desktop hides this; a Linux host does not.
- `app` has no EVAL, no SCRIPT, no FUNCTION management and no MULTI/EXEC/WATCH: the role is an explicit allowlist. The one server-side code it can run is the two functions of `cacheguards.lua`, by name (`+fcall|fill_if_lease +fcall|put_if_newer`), which the guarded patterns need (next section). Pub/sub is not granted either.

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
backoff; let the short TTL release it. The lock is only the lease: filling "only while my token is still the lease" is
`fill_if_lease` (next section). A compare-and-delete release is not shipped: let the TTL release the lease, or DEL the lease key together
with the value key on a write (one DEL, atomic).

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

## Guarded writes (the atomic compare the cache-patterns contracts need)

Cache-aside's guarded fill, write-through's version guard, the negative marker, two-tier's second-tier fill, the hot-key replica fill
and the stampede lease's token all need ONE atomic compare-and-set from the store: plain GET then SET is a check-then-act race
(`cache-patterns/patterns/contracts/aside.md`, "Store requirements"). Options weighed:

| Option | What the app role gets | Verdict |
|---|---|---|
| (a) WATCH / MULTI / EXEC | five transaction commands; no new key reach | works, not shipped: every client in every language must write the retry loop right, a pooled connection that leaks a WATCH or an open MULTI corrupts the next caller, hot keys retry-storm, and cluster mode needs every key in one slot. Use it where the platform forbids functions (some managed services). |
| (b) reviewed functions, called by name | `+fcall\|fill_if_lease +fcall\|put_if_newer` and nothing else scripting-related | **shipped.** One round trip, one reviewed implementation for every language, atomic because the server runs a function to completion. |
| (c) leave it | nothing | the race is bounded only by the TTL (the contracts' `guard: none`): a stale value for up to `ttl_ms` |

Why (b), and what it costs. A function runs with the CALLER's ACL: every `redis.call` inside is checked against the app user's commands
and key patterns, so a function cannot leave `app:*` or run a command the app could not run directly (proven live: a call that names
a key outside the prefix is refused). The ACL names the functions (`+fcall|<name>`, a first-argument rule): FCALL of any other function is
refused, so a function an admin loads later is not reachable by accident, and the app can neither load nor replace a library
(`FUNCTION LOAD/DELETE/FLUSH/RESTORE`), list them, `EVAL`, `EVALSHA`, `SCRIPT LOAD` or call the `_RO` variants. The code is part of
the trusted base: it is short, loop-free, uses only `GET SET DEL HGET HSET PEXPIRE` with literal names, takes every key from `KEYS`,
and `cache-check.sh` fails on anything else. What it does not give: it is Valkey/Redis 7+ function API only, and a function library lives in
memory, so a restart empties it. The `functions` compose service reloads it as the `loader` user (only `FUNCTION LOAD`/`LIST`, no keys)
within seconds; until then a guarded fill errors and the client fills nothing, which is the safe side.

- `fill_if_lease(KEYS value_key lease_key; ARGV token value ttl_ms release)`: stores only if `lease_key` still holds `token`; `release` 1 deletes the lease
  (single-use), 0 keeps it (the stampede lease). Returns 1 stored, 0 refused. A write voids every lease with one `DEL value_key lease_key`.
- `put_if_newer(KEYS key; ARGV version ttl_ms mode [value])`: a version lower than the stored one is refused; equal or higher replaces. Versions are
  canonical decimal strings compared by length then bytes, exact for any size. `mode tombstone` stores the version without a value.
- The `loader` user is the one account that can load ARBITRARY libraries (FUNCTION LOAD accepts any code). Its password is held only by the `functions` sidecar
  (a compose secret mounted in that one container) and by the operator who generates the secrets; it has no key access, no data command and no channels, and the
  `app` role cannot authenticate as it or use its commands (proven live: app FUNCTION LOAD is NOPERM). Treat it like `admin` when rotating.
- What the guards are not: they stop races between honest clients. Commands inside a function run under the caller's ACL, so the `app` role holds SET/HSET/DEL
  itself and a plain `SET app:x` skips the guard; the store does not enforce use of the functions.
- Loader risks: whoever holds the `loader` password can `FUNCTION LOAD REPLACE` the library and so change what the app's two allowed calls do, and can stall the
  server with a function that never returns (the app role cannot). `FUNCTION LOAD REPLACE` cannot be denied by an ACL while `FUNCTION LOAD` is allowed. An
  administrator must never `FCALL` a library function by hand: it would run with admin rights.
- ACL selectors: a selector `( ... )` on a user is a second permission set; proven live that `(~app:* +eval)` on the app user lets EVAL run, so the check refuses any
  token that starts with `(` or ends with `)` on a non-admin user (rule `ACL-SELECTOR`).
- Quoted tokens: OBSERVED on the pinned Valkey 9.2.1 with a throwaway server (guards lane): an ACL file line carrying `"+eval"` or `'+eval'` is REJECTED, the server aborts
  start-up with an ACL syntax error, and the same line with an unquoted `+eval` loads and EVAL runs. So a quoted token is not a silent grant on this version; the check
  still refuses any token containing a quote character on a non-admin user (rule `ACL-QUOTE`), because another version might strip the quotes and grant.
- The `+fcall|<name>` form is a first-argument rule; it is reported as a deprecated ACL form (not verified here against the server's own documentation). If a
  future server dropped it, the ACL file would be rejected at load, which is a loud start-up failure rather than a silent grant (an invalid ACL file refusing to
  load is the behaviour this module relies on for permission errors; an unknown-rule rejection was NOT tested). No selector-free way to name the allowed
  function is known today; re-evaluate on the next major version and keep the pinned version until then.
- Threat model of the `FUNC-*` checks: they are regex-based and guard against HONEST DRIFT (someone adds a command, drops a TTL, renames a function); they do not
  defend against a deliberately obfuscated library. Review a change to `cacheguards.lua` as a change to the trusted base.
- Taking a lease needs no function: `SET lease token NX PX ttl` (the contract's SET-if-absent).

Proof: `scripts/cache-guards-live.sh` (real server): the stale-set race, a late setter with an old token, the version guard (also after a tombstone and for
versions past 2^53), a concurrent storm, the denials, and the library coming back after a deletion and after a restart.

## Eviction and persistence

`maxmemory` bounds the cache; `allkeys-lfu` evicts the least frequently used keys (switch to `allkeys-lru` if access is
recency-driven and measured hit ratios say so). `volatile-*` policies would let an app that forgets a TTL fill the
instance, so they are not used. `save ""` and `appendonly no`: a restart empties the cache and clients must survive a cold
start. The durable overlay switches to `noeviction` and AOF; mixing durable data with an `allkeys-*` policy is a design error.

## Not done

- No Redis Cluster / replication profile: the guard functions take every key from `KEYS`, and `CLIENT.md` names keys with a `{<id>}` hash tag so a value, its lease and its lock share one slot (`app:v1:user:{42}`, `app:v1:user:lease:{42}`); cluster mode itself has NOT been run.
- Not proven: the functions on any engine or version other than the pinned Valkey 9.2.1; on a managed service that forbids FUNCTION, use option (a) and prove it there.
- A restart empties the function library: the `functions` sidecar restores it (live-proven within a bounded wait), but there is no alert on "library missing" yet (the exporter metric for it was not verified); a guarded fill during that window errors and fills nothing.
- No atomic multi-key delete across hash slots, no client library: `CLIENT.md` gives the commands and the rules, the service writes the thin port.
- The `functions` service holds the `loader` password; rotating it is the same operator step as the other passwords and is not automated.
- Persistence is off in the cache profile; with the durable overlay the library is persisted with the data; the loop does `FUNCTION LOAD REPLACE` on its first pass after the sidecar starts (so a new release of the file takes effect) and reloads later only when the library is absent (not proven live).
- Host kernel settings, managed-service parameter groups and certificate rotation against a real CA are not provable here.

## Gates

`make check-fast` (static, hermetic) · `make verify` (+ promtool in the pinned image) · `make test` (live: real server and
exporter, `CONFIG GET` matrix, ACL NOPERM matrix, TLS-only, eviction, restart, durable overlay, scrape vs `required-metrics.txt`).

`bash scripts/cache-guards-live.sh` (live, about a minute): the guarded operations and the denials above, on the pinned server.
