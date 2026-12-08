# CLIENT.md - using the cache-memcached unit from a service

What a service does on this store to implement each cache-patterns contract: the commands, what the store
guarantees, what falls back to the TTL bound, and how to behave on an error. The rules themselves live in the contracts
(`cache-patterns/patterns/contracts/`, the cache-patterns module); this file does not restate them.
Every sequence below that says "proven" is run against the real pinned server by `scripts/cache-memcached-guards-live.sh`.

## Connection settings the unit implies

| Setting | Value | Why |
|---|---|---|
| Servers | the list in `ring.json` / `MEMCACHED_SERVERS` (`memcached:11211` in the dev profile) | one ring definition for every client of every language |
| Transport | dev profile: plaintext on an internal network; prod overlay (`compose.tls.yml`): TLS 1.2 or 1.3 with a CLIENT CERTIFICATE (`ssl_verify_mode` requires it) | there is no password: the boundary is the network plus mutual TLS |
| Authentication | none (SASL is not built in; the clear-text `-Y` file is refused by the check) | |
| Protocol | text and meta only (`-B ascii`); the binary protocol is refused | a client that speaks binary (memjs) cannot be used |
| Keys | at most 250 bytes, no spaces or control characters; `<service>:<schema-version>:<entity>:<id>` | |
| Value size | below `-I` (1 MB) including the item header | a larger value is refused by the server: check the size in the client first |
| Connect timeout | tens of ms | README: set connect, read AND write timeouts in tens of ms |
| Read / write timeout | tens of ms | the cache is an optimisation; a slow cache is worse than a miss |
| Pool | (client processes x pool size) x 2 stays under `-c` (1024); `listen_disabled_num` rising means it did not | |
| Retries | none on a read; never retry `incr`/`decr`/`append` blindly; a `cas`/`add` retry means re-reading first | |

## What the store guarantees, and what it does not

- Every single command on one item is atomic: `add` (store only if absent), `cas` (store only if the item's CAS token is unchanged), the
  meta equivalents (`ms` with `C`, `md`, `mg` with `N`). That is all of it.
- NOT available (an absence cannot be proven by a probe; it follows from the command set): an atomic check across TWO keys (memcached has no scripts and no transactions), a lease that outlives the item, a
  persistent tombstone, ordering between clients. Eviction (LRU at `-m`) can remove ANY item, including a lease or a tombstone: the guard then fails
  open and the TTL is the bound.
- `cas` on a missing key answers `NOT_FOUND`: it never creates. `add` creates only when nothing is there. So a fill of an ABSENT entry is `add`; a fill
  of a PRESENT one is `gets` then `cas`.
- TTLs are WHOLE SECONDS. `exptime` 0 means NEVER expire (proven: `mg t` reports -1); a value above 2592000 (30 days) is read as an ABSOLUTE unix time
  (proven: 2592001 stores and is gone at once); a negative value expires at once. Rule (a client convention, not something the server checks, so NOT proven): `ttl_seconds = max(1, ceil(ttl_ms / 1000))`, applied AFTER
  the jitter, and a result above 2592000 is clamped. A 1 s entry lives about 1 to 2 s (proven: gone within 2.2 s).

## What a client does on an error

1. A store error (timeout, connection reset, `SERVER_ERROR`, a closed socket) is NEVER a cached absence, a hit, or a marker. A read becomes a miss that
   reads the origin and does not fill; a fill is "not filled".
2. Fail open to the origin with a bound: a semaphore or the single-flight of `stampede.md` caps concurrent origin loads while the store fails;
   callers beyond the cap wait briefly or are shed.
3. A refused guarded fill (`NOT_STORED`, `EXISTS`, `NOT_FOUND`, meta `NS`/`EX`/`NF`) is a normal outcome: serve the value you loaded, cache
   nothing, count `fill_refused`.
4. `NOT_STORED` from `add` means someone else created the key: go back to `gets`, do not loop more than a small fixed number of times.

## The guarded fill, two ways

Classic text commands (any client). The value is an envelope whose first byte says what it is, so a lease can never be mistaken for data:
`L:<token>` is a lease, `V:<payload>` is a value, `N:` is an absence marker (a third tag, never a `V:` value) (the version guard uses `<version>|<payload>`, empty payload = tombstone).

- Miss: `gets k` returns nothing. Take the lease: `add k L:<token> <lease_s>`. `STORED` = you won; `NOT_STORED` = another reader holds it
  (or the value arrived): re-read; if it is a lease, load from the origin, serve, do NOT fill.
- Fill: `gets k`. If the item is `L:<your token>`: `cas k V:<value> <ttl_s> <cas token>`; `STORED` = filled. Anything else (missing, another token,
  a value) = refuse. A writer's `delete k` removes the lease, so the late filler finds nothing (`gets` empty, or `cas` answers `NOT_FOUND`), or a newer
  lease (`EXISTS` on the old token). Proven, with a control in which an unguarded `set` DOES cache the stale value.
- Write: commit to the origin, then `delete k`. Never `set` after a write.

Meta commands (the module's flow, see README): `mg k N<lease_s> v c t` on a miss returns `W` (you fill) with a CAS token, or `Z` (another reader fills);
fill with `ms k <len> C<token> T<ttl_s>`; invalidate with `md k` (item gone) or `md k I T<s>` (item kept, stale, served with `X`, the first reader
wins the refill with `W`). A fill carrying a token from before the `md` is refused. Proven for both forms.

## Per contract

| Contract | Commands on this store | Guaranteed | Falls back to the TTL bound |
|---|---|---|---|
| `cache-patterns/patterns/contracts/aside.md` | the guarded fill above | the stale-set race is closed while the lease item exists | a lost delete; a lease or value evicted; a lease TTL shorter than the load (the fill is refused, the loaded value is served) |
| `cache-patterns/patterns/contracts/write_through.md` | absent entry: `add k <ver>\|<value> <ttl_s>`; present: `gets k`, compare versions in the client, `cas` with the token; `NOT_STORED` or `EXISTS` = re-read and compare again; a tombstone is `<ver>\|` stored the same way | an older version never replaces a newer one while the entry or tombstone exists (proven: two writers, stale token refused) | `delete`, expiry and eviction forget the version: an older fill can win for up to the TTL (proven) |
| `cache-patterns/patterns/contracts/stampede.md` | use the item's own lease (the guarded fill): there is no atomic check of a lock key against a value key, so a separate `lock:k` plus `set k` is a check-then-set with a narrow window | single-flight per item through `add` | a late setter whose lease was voided by nothing but expiry: the TTL |
| `cache-patterns/patterns/contracts/negative.md` | the marker is the item `N:` (not `V:`) stored with its own short `neg_ttl_s`, filled with the same lease-then-`cas` sequence as aside; create: `delete k` | a marker computed before a create is refused (proven for the fill sequence with `V:` payloads; a marker-specific case is NOT in the lane) | a row created behind the cache's back: `neg_ttl_s` |
| `cache-patterns/patterns/contracts/two_tier.md` | L2 exactly as aside; L1 in process; the invalidation bus is NOT memcached (it has no pub/sub) | a refused L2 fill fills neither tier | a lost or delayed bus message: `l1_ttl_ms`, never past the L2 entry |
| `cache-patterns/patterns/contracts/guards.md` | replicas `k#0 .. k#N-1`, each its own item with its own lease; a write is N `delete` commands (NOT atomic); value cap checked in the client | each replica fill is guarded | a delete that reached some replicas only: stale for up to `ttl_ms` on the others |
| `cache-patterns/patterns/contracts/swr.md` | meta: `md k I T<s>` marks stale and keeps the item; `mg k v c t` returns `X` (stale) with `W` to ONE refresher; or an envelope with `stored_at` and a longer retention `T` | one refresher per stale item | the served age is bounded by the contract |
| `cache-patterns/patterns/contracts/read_through.md` | `mg`/`get`, load, `set k V:<value> <ttl_s>` (unguarded by the contract's own rule 5) | a store failure still yields the loader's value | a fill racing a delete: until the TTL |
| `cache-patterns/patterns/contracts/ttl_jitter.md` | jitter in milliseconds, then `max(1, ceil(ms / 1000))` seconds | the rounded TTL is what the server applies | for a base of a few seconds the whole-second rounding is as wide as the jitter band: the band is then coarser than the contract states |
| `cache-patterns/patterns/contracts/write_behind.md` | the acknowledged value is a plain `set`; the queue is never kept in memcached | none for the queue | memcached evicts and does not persist: a queue kept here is lost on eviction or restart |

## Metrics a client emits

Counters (labels: `cache`, `outcome`): `hit`, `miss`, `fill_ok`, `fill_refused`, `lease_held`, `add_lost` (an `add` that found the key created),
`cas_exists`, `store_error` (by class: timeout, connection, server_error), `origin_load`, `origin_error`, `older_refused`, `negative_hit`.
Histograms: cache call latency by command; origin load time. Gauge: in-flight origin loads against the cap. Server side is scraped already
(`observability/required-metrics.txt`): watch `listen_disabled_num` and evictions next to the client's `store_error`.
