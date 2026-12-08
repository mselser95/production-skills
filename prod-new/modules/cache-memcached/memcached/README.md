# memcached unit

A pinned, hardened memcached 1.6.45 (digest in `image.lock`; 1.6.46 was under the 7-day minimum age when this was
built) with an exporter, alerts and a runbook. RAM only: there is no volume, and a restart is a cold cache.

| File | What |
|---|---|
| `compose.yml` | dev profile: plaintext on an INTERNAL network, no published port, read-only rootfs, caps dropped, uid 11211 |
| `compose.tls.yml` | PROD overlay: `-Z`, client certificate required (`ssl_verify_mode=2`), TLS >= 1.2 (`ssl_min_version=2`) |
| `compose.observability.yml`, `compose.observability.tls.yml` | memcached-exporter v0.18.0 by digest, `--no-collector.slab`; the second one speaks mutual TLS |
| `ring.json` | the ONE ring definition every client loads (below) |
| `observability/` | `required-metrics.txt` (from a real scrape), alert rules + promtool tests, `RUNBOOK.md` |
| `tls/tls-init.sh` | throwaway CA and certificates for LOCAL tests only |

Run: `make -C memcached check-fast | verify | test` (`test` runs `scripts/cache-memcached-live.sh`: a real container, a
real TLS handshake, the settings compared with the declared flags).

## TLS key permissions

`tls/tls-init.sh` writes private keys `0600` in a `0700` directory (certificates `0644`), owned by the uid that ran it.
`compose.tls.yml` runs memcached, and `compose.observability.tls.yml` the exporter, as `${MEMCACHED_UID}:${MEMCACHED_GID}`
(defaults 11211 for memcached, 65534 for the exporter). On a Linux host set `MEMCACHED_UID` and `MEMCACHED_GID` to the
uid/gid that owns the key files, or the container cannot read them; Docker Desktop hides this, so test on Linux.
`cache-memcached-live.sh` proves it in a named volume: the owner uid starts TLS with the 0600 key, another uid is refused.

## Flags and why

`-U 0` UDP off (explicit: the 2018 reflection DDoS used exposed UDP/11211). `-B ascii` text and meta only; the binary
protocol is deprecated and is refused (the live script proves it, with a `-B auto` control server that DOES answer).
`-m 64 -c 1024 -t 4 -I 1m` sized and bound: `-m` caps item memory only, so the container limit is `-m` x 1.25 + 64 MB
(a rule of thumb, not an official number); `-c` must exceed (client pods x pool size) x 2 (watch `listen_disabled_num`);
`-t` never above the core count. `-A`, `-vv`, `-S`, `-Y` are refused by the check. memcached has no real auth: SASL needs
a SASL build and the clear-text `-Y` file is experimental. The boundary is the network plus mutual TLS in the prod overlay.
`ssl_min_version` takes a NUMBER (0 to 3). Below TLS 1.2 is refused by the image's OpenSSL 3 default anyway; `ssl_min_version=2` pins 1.2 regardless of that default, and the live script proves the flag works with a min=3 server that refuses `-tls1_2` (min=2 accepts it). The name `tlsv1.2` is refused at startup (observed on the 1.6.45 binary).
`flush_all`, `stats cachedump` and `watch` are open to anyone who can connect: that is why the port is never published.

## memcached or Redis

Choose memcached when the workload is a plain cache of small-to-medium values by key, you want multi-threaded throughput
on one node, a simple failure model (a lost node is a miss wave, nothing to repair) and no persistence. Choose Redis when
you need data structures (sorted sets, streams, pub/sub), persistence or replication, server-side scripting, atomic
multi-key operations, or a cache you cannot afford to lose cold. memcached has no replication, no persistence and no
cluster protocol: distribution is the clients' job (the ring below). If a loss of the cache is an outage rather than a
slowdown, it is not a cache: use a database.

## The meta protocol and stampede protection

New clients should speak the meta protocol (`mg ms md ma mn`; docs.memcached.org/protocols/meta). It carries what "Scaling
Memcache at Facebook" (NSDI 2013) did with leases: on a miss the server hands ONE client a token to refill the value and
tells the others to wait, so a hot key expiring does not send every request to the database. In meta terms:

- miss path: `mg key N30 v c t` vivifies the key; one caller gets `W` (you win, refill it), the others get `Z` (someone
  is refilling: wait a few ms with jitter, or serve stale);
- the winner stores with `ms key <len> C<cas> T<ttl>`;
- invalidate with `md key I T30`: the item is marked stale, readers get `X` and the first one gets `W` while the rest are
  served the stale value; this is the "delete, never set, after a write" rule of the paper (mcsqueal invalidation);
- `q` and `k`/`O` flags pipeline; `b` carries binary-safe base64 keys; `mn` is the cheap health probe.

`scripts/cache-memcached-live.sh` runs exactly this flow against the real server (W then Z, `md I`, then X plus W).
Not adopted from the paper: UDP gets, regional pools, cold-cluster warmup. The gutter pool (about 1% of the cluster, short
TTL) is a multi-node profile and not in this single-node default.

## Clients: an honest gap

No maintained client with meta-protocol support was verified. Checked by grep of the default branch on 2026-12-04:
`pymemcache` (`pymemcache/client/base.py`) and `gomemcache` (`memcache/memcache.go`) contain no meta commands. Not verified
either way: the Node (`memjs` is binary + SASL, so it cannot talk to `-B ascii`; `memcache-plus`) and Rust (`memcache`,
`memcache-async`) clients. So: put a thin `Cache` port (get, set, delete with TTL, single-flight) in each service, speak
raw meta commands over a pooled socket if you want leases, or fall back to in-process single-flight (a per-key mutex) plus
TTL jitter with a text-protocol client. Always set connect, read AND write timeouts in tens of milliseconds, fail open
(treat every error as a miss), never retry `incr` blindly, keys <= 250 bytes with a version prefix, always a TTL with jitter.

## Guarded fills for the cache-patterns contracts

The contracts' guarded fill, version guard and stampede lease need one atomic compare per item. memcached gives it per item and no more: `add`
(only if absent), `cas` with the CAS token from `gets`, or the meta `mg N` / `ms C<token>` / `md` triple. `CLIENT.md` lists the exact sequences
for every contract, the TTL rules (whole seconds, 0 never expires, above 30 days is an absolute time, round up after jitter), connection settings,
error handling and the metrics to emit. `scripts/cache-memcached-guards-live.sh` proves them on the pinned server: the stale-set race with
`gets`/`add`/`cas` and with `mg`/`md`/`ms`, a concurrent creation making `add` fail, the version guard and its tombstone, and the TTL units.
It cannot do an atomic check across two keys: a lock key plus a value key is a check-then-set; use the item's own lease.

## The ring

Servers do not know about each other. `hash % N` remaps almost every key when N changes; a consistent-hash ring (ketama)
remaps about 1/N. `ring.json` is the single definition (hash, virtual points, node order and weights, key prefix,
timeouts) that every client of every language loads, from a file or from `MEMCACHED_SERVERS`. Clients that disagree on the
ring never see each other's keys, so cross-language sharing needs one ring file or a proxy (memcached's built-in proxy,
`-o proxy_config=...`, or mcrouter); neither ships here. gomemcache's default selector is not ketama: give it a
`ServerSelector` built from `ring.json`.

## Not done

- No atomic operation across two keys, so no separate lock-key guard (the contracts' stampede rule 5 on memcached uses the item's own lease); a hot-key
  write is N independent deletes, and a partial one leaves stale replicas until their TTL.
- The guards lane runs the dev profile (plaintext, internal network) and the pinned 1.6.45 only: the prod TLS overlay and other versions are not exercised
  by the guarded sequences, and the exact meta status codes (`HD`, `NF`, `EX`, `NS`) were observed on 1.6.45, not on every version.
- Not proven: a lease or tombstone evicted under memory pressure (the guard then fails open and the TTL is the bound); the ring across two languages.
- No client library and no verified maintained client with meta support (see above); `CLIENT.md` is the specification a thin port implements.
- No alert on the share of refused fills or lost `add`s: those are client metrics, and only the server side is scraped here.
- No authentication beyond network and mutual TLS, no persistence, no replication: by design.
