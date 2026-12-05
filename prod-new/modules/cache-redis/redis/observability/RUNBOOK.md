# Cache runbook (Valkey, `cache-redis` module)

Every alert in `alerts/redis.rules.yml` has a section here named exactly like the alert
(`scripts/cache-check.sh` fails an alert without one). The cache is a CACHE: the source of
truth is elsewhere, so the first question in every incident is "does the application still
work, only slower?". If it does not, that is an application bug (no fall-through on a miss
or error), not a cache incident.

Access: operators use the `admin` ACL user from inside the container network, never from
outside. Credentials come from the secret store, never from this file.

## CacheDown

`redis_up == 0` for 1 minute: the server is down, or the exporter cannot log in.
1. `docker compose ps` / pod status: is `valkey` running and healthy?
2. `docker compose logs valkey --tail 50`: look for `Aborting Valkey startup because of ACL errors`
   (bad ACL file), `FATAL CONFIG FILE ERROR` (bad conf line), or an OOM kill (container
   memory limit below maxmemory plus headroom).
3. Server up but exporter down: exporter log shows `NOAUTH`/`WRONGPASS` (monitor password
   differs from the ACL hash) or a TLS verification error (certificate expired or the CA
   changed). Never fix this with `--skip-tls-verification`.
4. A restart empties a cache profile instance: expect a miss storm on the source of truth;
   watch CacheHitRatioLow afterwards.

## CacheExporterAbsent

No `redis_up` series for 5 minutes: Prometheus is not scraping the exporter at all. Check the
scrape target, the exporter container and the network path. This alert exists because
`redis_up == 0` can never fire when the series is missing.

## CacheEvictions

`rate(redis_evicted_keys_total[5m]) > 0` for 15 minutes. Under `allkeys-lfu` a full cache
evicting is normal; a sustained rate means the working set does not fit.
1. Compare `redis_memory_used_bytes` with `redis_memory_max_bytes` and the hit ratio.
2. Find big or immortal keys: `SCAN` with `MEMORY USAGE` from the admin user (never `KEYS`),
   and check that every application SET carries a TTL.
3. Raise `maxmemory` in `conf/valkey.conf` AND `conf/expected-config.txt` AND the container
   `mem_limit` (keep about 50% headroom), or shrink what is cached. Restart empties the cache.

## CacheHitRatioLow

Hit ratio below 80% for 15 minutes with traffic. After a restart or a key-version bump this
is expected and clears by itself. Otherwise: keys expire too early (TTL too short), the
working set exceeds memory (see CacheEvictions), or the key schema changed without warm-up.
Do not tune the policy before measuring hits and misses per service prefix.

## CacheMemoryNearMax

Used memory above 90% of `maxmemory` for 10 minutes. With an eviction policy a cache at its
limit is normal, so treat this as a capacity signal together with CacheEvictions and
CacheHitRatioLow. On the durable overlay (`noeviction`) this is urgent: writes fail with OOM at
100%. Raise `maxmemory` and the container limit, or delete data.

## CacheClientsNearMax

Connected clients above 80% of `maxclients`. Usual cause: a client without a bounded pool or
without timeouts, leaking connections. Inspect with `CLIENT LIST` (admin); fix the client
pool size. Raising `maxclients` hides the leak and costs memory.

## CacheRejectedConnections

`redis_rejected_connections_total` increased: `maxclients` was reached and connections were
refused, so callers see errors or fall through to the source of truth. Treat it like
CacheClientsNearMax, immediately: find the connection hog, restart that client first.

## Host facts the container cannot prove

`vm.overcommit_memory=1` (background save and fork), transparent huge pages set to
`madvise` or `never`, and `net.core.somaxconn` are HOST settings. `valkey-server
--check-system` prints warnings about them; they are not checked by this module.

## Backup and restore

Cache profile: nothing to back up, a restart is the restore. Durable overlay: `BGSAVE`, copy
`/data/dump.rdb` and the AOF directory off the volume; restore by placing them in an empty
volume and starting the container.
