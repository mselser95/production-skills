# memcached runbook

memcached is RAM only and has no replication. A restart is a COLD cache by design. Alerts link to the headings
below (`RUNBOOK.md#<heading>`). Commands use `nc`; in the TLS profile use `openssl s_client -connect host:11211
-cert client.crt -key client.key -CAfile ca.crt` instead. Never expose the port: the network is the boundary.

## MemcachedDown

1. `docker compose ps` / `kubectl get pods`: is the container running and healthy? `docker logs` shows the start
   error. A TLS start error such as "could not parse argument to ssl_min_version" means a wrong `-o` value
   (`ssl_min_version` takes 0-3, not a name).
2. If it restarted: the cache is cold. Expect the origin (database) to take every request at once. Clients using
   the meta protocol get stampede protection from `mg key N30` (one winner `W`, the rest `Z` wait or serve stale);
   clients without it need in-process single-flight. Shed load at the origin first if it is falling over.
3. Exporter up but `memcached_up 0`: the exporter cannot reach or handshake with memcached (TLS client
   certificate, `--memcached.tls.server-name`, expired certificate).

## Connection limit

Alerts: MemcachedNotAcceptingConnections, MemcachedConnectionsNearLimit, MemcachedConnectionsRejected.

1. `printf 'stats\r\nquit\r\n' | nc -w1 HOST 11211 | grep -E 'curr_connections|listen_disabled_num|rejected_connections'`.
2. `listen_disabled_num` must stay 0. Raise `-c` to above (client pods x pool size) x 2 in `compose.yml` and
   `compose.tls.yml` together (the check script compares them), or shrink client pools. `-c` also needs file
   descriptors: the container `ulimit` must exceed it.
3. A connection leak in a client shows as `curr_connections` rising without traffic: restart that client.

## Low hit ratio

1. A cold cache after a restart recovers by itself; check `memcached_uptime_seconds`.
2. Otherwise: did a deploy change the key prefix (`app:v1:` in `ring.json`) so every key missed once? Are TTLs too
   short? Are clients in different languages using different rings (they then never see each other's keys)?
3. Evictions at the same time (below) mean the cache is too small.

## Evictions

Alerts: MemcachedEvictions, MemcachedEvictingHotItems, MemcachedMemoryNearLimit, MemcachedSetsFailing.

1. `stats` -> `evictions`, `evicted_active`, `evicted_unfetched`. Unfetched evictions are healthy churn;
   ACTIVE ones mean items still in use were pushed out.
2. Raise `-m` (and the container `mem_limit`: keep -m x 1.25 + 64 MB) or add a node to the ring (about 1/N of the
   keys move: expect a miss wave). `-m` caps item memory only, not the whole process.
3. `item_no_memory` (SetsFailing): values larger than the free slab class; raise `-m`, or lower value sizes.

## Item too large

A client stores values over `-I` (default 1m). The set fails every time. Fix the client (compress, split, or
store a pointer). Raising `-I` wastes slab pages: change it in both compose files and the README table together.

## Stampede on a hot key

Use the meta protocol: `mg key N30 v c` on a miss returns `W` to one client and `Z` to the rest; the winner
refills with `ms key ... C<cas>`; invalidate with `md key I T30` so readers serve the stale value (`X`) while one
refreshes. See the README and "Scaling Memcache at Facebook" (NSDI 2013, leases).
