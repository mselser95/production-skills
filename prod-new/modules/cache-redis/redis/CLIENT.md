# CLIENT.md - using the cache-redis unit from a service

What a service does on this store to implement each cache-patterns contract. The contracts own the rules
(`cache-patterns/patterns/contracts/`, the cache-patterns module); this file gives the commands, what the store guarantees,
what falls back to the TTL bound, and how to behave on an error. Nothing here restates a contract's rules: read the
contract, then the row for it below.

## Connection settings the unit implies

| Setting | Value | Why |
|---|---|---|
| Scheme | `rediss://` (TLS 1.2 or 1.3), port 6379 | `port 0`: no plaintext listener |
| Server certificate | verify it against the CA the unit was issued from (`tls_ca`) | never skip verification |
| Client certificate | not required (`tls-auth-clients optional`); send one only when the deployment sets `yes` | the ACL password is always required |
| User | the service's own ACL user (the template names it `app`), password from the secret store | `default` is off; one user per service, key prefix `<user>:` |
| Keys | value `<user>:<schema-version>:<entity>:{<id>}`, lease `<user>:<schema-version>:<entity>:lease:{<id>}`; every key under the user's prefix | any other key is `NOPERM`. The `{<id>}` hash tag puts a value, its lease and its lock in ONE slot, so `UNLINK value lease` works on a cluster (cluster mode itself has not been run) |
| Database | 0, no `SELECT` | |
| Connect timeout | 1-2 s | README: short timeouts, an error is a miss |
| Read and write timeout | 100-500 ms | same; set both, a missing timeout turns a slow cache into an outage |
| Pool | size = peak concurrent cache calls per process, not more; (processes x pool size) x 2 stays well under `maxclients` (10000) | pool exhaustion shows as `CacheClientsNearMax` and `CacheRejectedConnections` |
| Idle connections | recycle below the server `timeout` (300 s) | the server closes idle sockets; a pooled dead socket is a first-call error |
| Commands the client uses | `GET SET HGET HMGET HSET DEL UNLINK EXISTS PEXPIRE PTTL FCALL fill_if_lease FCALL put_if_newer` | what the ACL actually grants is wider: ALL of `@string` and `@hash`, `@connection` minus `CLIENT TRACKING/CACHING`, `DEL UNLINK EXISTS EXPIRE PEXPIRE EXPIREAT PEXPIREAT TTL PTTL PERSIST TYPE TOUCH`, and the two `FCALL` names (see `conf/users.acl.example`) |
| Not available | `EVAL*`, `SCRIPT`, `FUNCTION`, `WATCH/MULTI/EXEC`, `SCAN/KEYS/DBSIZE`, pub/sub, `CLIENT TRACKING` | denied on purpose; a client that needs one is asking for a different design |

Pipelining independent commands is fine. Do not pipeline `FCALL` calls whose results you must read before the next
(each guarded call is already one atomic round trip).

## What the store guarantees, and what it does not

- `fill_if_lease` and `put_if_newer` are atomic: the server runs each to completion; no other command interleaves. They are the
  only compare-and-set; everything else is a plain command.
- Every key a function writes carries a TTL (the function refuses a call without a positive `ttl_ms`).
- Not guaranteed: a delete the network lost, an entry the store evicted (`allkeys-lfu` under `maxmemory`), a restart (empty cache, no
  persistence). All three fall back to the TTL bound each contract states. The version guard in particular remembers a version only
  while the entry or tombstone exists.
- A restart also empties the function library; the `functions` sidecar restores it within seconds. A guarded call in that window
  returns an error (`Function not found`): treat it as "no fill", count it, do not retry in a loop.

## What the guards do NOT stop

The guards close RACES between honest clients (a late fill after a delete, an older version after a newer one). They are not an access control:
commands inside a function run under the CALLER's ACL, so the app role holds `SET`, `HSET` and `DEL` itself, and a plain `SET <user>:...` skips every
guard. A client that bypasses the functions, or a bug that writes without them, is outside what the store enforces; keep every write of a guarded
key behind the one helper that calls the functions.

## What a client does on an error

1. A store error (timeout, connection reset, `LOADING`, `OOM`, `Function not found`, any `-ERR`) is NEVER a cached absence, never a hit and
   never written back as a marker. For a read it is a miss that reads the origin and does not fill; for a fill it is "not filled".
2. Fail open to the origin, with a bound: a semaphore (or the single-flight of `stampede.md`) caps the concurrent origin loads while the
   store is failing, sized from what the origin can take; callers beyond the cap wait briefly or are shed, they do not all load.
3. A refused guarded fill (`0`) is a normal outcome, not an error: serve the value you loaded, cache nothing, count `fill_refused`.
4. `NOPERM` and `WRONGTYPE` are bugs in the service (wrong key prefix, a plain string where a versioned hash lives): fail loudly in tests,
   degrade like any other store error in production.
5. Never retry a write blindly after an ambiguous failure for a pattern that is not idempotent; the two guarded calls and plain `SET`/`DEL` are
   idempotent for a given token or version, so one bounded retry is safe.

## Per contract

Lease key naming: `<user>:<schema-version>:<entity>:lease:{<id>}` next to the value key `<user>:<schema-version>:<entity>:{<id>}` (same `{<id>}` hash tag, so one slot on a cluster). A WRITE voids every lease with one `UNLINK value_key lease_key`
(one command, atomic). Taking a lease is `SET lease_key <token> NX PX <lease_ms>` (a fresh random token per attempt): `OK` = you hold it; nil = held by
someone else. Never take a lease with a TTL of 0 or without one.

| Contract | Commands on this store | Guaranteed | Falls back to the TTL bound |
|---|---|---|---|
| `cache-patterns/patterns/contracts/aside.md` | read: `GET key`; miss: `SET lease NX PX`, load, `FCALL fill_if_lease 2 key lease token value ttl_ms 1`; write: commit, then `UNLINK key lease` | a fill whose lease was voided or replaced since the miss is refused (stale-set race closed, proven live) | a lost delete; an evicted key; a held lease that expires before the loader finishes (the fill is then refused, the loaded value is still served) |
| `cache-patterns/patterns/contracts/write_through.md` | put: commit, then `FCALL put_if_newer 1 key version ttl_ms value <v>`; repair a failed put: `FCALL put_if_newer 1 key version ttl_ms tombstone`; read: `HMGET key v d` (no `d` = tombstone = miss) | an older version never replaces a newer one, also past 2^53 and across digit counts; a tombstone refuses older fills | the guard holds only while the entry or tombstone exists: expiry, eviction or a plain delete let an older fill win for up to the TTL |
| `cache-patterns/patterns/contracts/stampede.md` | take: `SET lock NX PX lease_ms` with a token; fill: `FCALL fill_if_lease 2 key lock token value ttl_ms 0` (release 0: the lease lives out its TTL); write: `UNLINK key lock` | a late setter with an old, expired or voided token is refused | a lock that expired while its holder still loads: the next holder loads too (bounded by `lease_ms`) |
| `cache-patterns/patterns/contracts/negative.md` | marker = a value in an envelope that cannot be data; fill: `FCALL fill_if_lease 2 key lease token marker neg_ttl_ms 1`; create: `UNLINK key lease` | a marker computed before a create is refused | a row created behind the cache's back is hidden for at most `neg_ttl_ms` |
| `cache-patterns/patterns/contracts/two_tier.md` | L2 exactly as aside; L1 is in-process. The invalidation bus is NOT this store: pub/sub and `CLIENT TRACKING` are denied to `app` | a refused L2 fill fills neither tier | a lost or delayed bus message: `l1_ttl_ms` (never past the L2 entry's life) |
| `cache-patterns/patterns/contracts/guards.md` | replicas `key#0 .. key#N-1`, each filled with `fill_if_lease` under its own lease key; write: one `UNLINK` naming the plain key, every replica and every lease; value cap checked in the client before any `SET` | each replica fill is guarded | a delete the store lost leaves that replica stale for at most `ttl_ms` |
| `cache-patterns/patterns/contracts/swr.md` | store an envelope `{value, stored_at}` with `SET key env PX retention`, where retention is longer than fresh + max(swr, sie); freshness is computed in the client; revalidation takes a lease and fills with `fill_if_lease` | the guarded refresh cannot overwrite a newer fill | the served age is bounded by the contract, not by the store |
| `cache-patterns/patterns/contracts/read_through.md` | `GET`, on a miss load, `SET key value PX ttl` (unguarded by the contract's own rule 5) | a store error still yields the loader's value | a write that deletes during a fill leaves the older value until the TTL; use aside where that is too loose |
| `cache-patterns/patterns/contracts/ttl_jitter.md` | compute the jittered TTL in the client and send it as an integer `PX` (at least 1); the functions take `ttl_ms` the same way | the TTL the client sends is the TTL stored | none |
| `cache-patterns/patterns/contracts/write_behind.md` | the acknowledged value is a plain `SET key value PX ttl`; the queue lives in the service process or its own durable store, never in this cache | none for the queue | this cache evicts and does not persist: a queue kept here is lost on eviction or restart; the read-after-eviction hazard of rule 6 applies |

## Metrics a client emits

Counters (one family per pattern; labels: `cache`, `outcome`): `hit`, `miss`, `fill_ok`, `fill_refused` (the guard did its job), `store_error` (by
error class: timeout, connection, noperm, function_missing, other), `origin_load`, `origin_error`, `lease_held` (told to wait or serve without filling),
`older_refused`, `tombstone_failed`, `negative_hit`. Histograms: cache call latency (by command) and origin load time. Gauge: in-flight origin loads against
the cap. The server side is already scraped (`observability/required-metrics.txt`); a rising `store_error` with `function_missing` means the
`functions` sidecar is down.
