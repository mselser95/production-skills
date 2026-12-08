# Work-queue runbook

One section per alert in `alerts/streams.rules.yml` (heading = alert name, checked by
`scripts/cache-check.sh`). Commands run as `admin` on the host (`VALKEYCLI_USER=admin
VALKEYCLI_AUTH=... valkey-cli --tls --cacert ... -h localhost`); never put the password on a
command line you share. `G` = group, `S` = stream.

Guarantees to keep in mind while triaging: delivery is AT-LEAST-ONCE. An entry can run twice
(crash before XACK, claim after min-idle); consumers dedup on the `idem` field. Nothing here is exactly-once.

## StreamsDown
The instance or its login is down. `docker compose ps`, then the server log. Producers get
connection errors: they must retry with the SAME `idem` key (a retry after a lost reply may create a
second entry; consumers absorb it). On restart the AOF is replayed: acknowledged writes
survive a process crash; after a HOST crash up to ~1 s under `everysec` is gone (see README, Durability).
If the volume is lost the queue is lost: producers must re-enqueue from their own record of truth.

## StreamsExporterAbsent
No `redis_up` for the job `valkey-streams`: the exporter is down or the scrape job has another
name. Every other alert here is blind until this is fixed. Check the exporter container and the
scrape config; do not silence the other alerts.

## StreamsAofUnhealthy
AOF is off, or the last AOF write failed (disk full, I/O error): acknowledged writes are NOT being
persisted and a restart loses the queue. `INFO persistence`: `aof_enabled`, `aof_last_write_status`.
Fix the disk first, then `CONFIG SET appendonly yes` only if it was switched off (it rewrites the
file); re-check `aof_last_write_status:ok`. Treat the period since the failure as unprotected.

## StreamsMemoryNearMax
The queue holds more than 80% of maxmemory. With `noeviction` XADD answers `OOM` at 100%:
producers see backpressure, nothing is dropped. Look at `XLEN` and `XINFO GROUPS S`: a
growing backlog (consumers slow or dead, see StreamsBacklogLag) or entries nobody trims (is the
janitor running? its bound is held back by a group with `pending > 0`, see StreamsPendingStuck).
Raise `maxmemory` (and the container memory limit) only after finding why it grew.

## StreamsBacklogLag
`redis_stream_group_lag` (entries added but not yet delivered to the group) stays above 1000:
consumers are down or too slow. `XINFO CONSUMERS S G` for each consumer's `idle`; scale consumers
or fix the handler. Entries are safe: the janitor never trims undelivered entries.

## StreamsPendingStuck
The group's pending list never reached zero in 15 minutes: entries are delivered and not acked.
`XPENDING S G - + 20` shows id, owner, idle ms and the delivery count. High delivery counts with
failing handlers become dead letters at the cap (StreamsDeadLetters). Idle owner with low counts:
the owner died; another consumer claims after min-idle (XAUTOCLAIM). If no consumer is running the
claim loop, nothing moves: start one. The janitor cannot trim past the oldest pending entry, so a
stuck entry also holds memory.

## StreamsConsumerStalled
A consumer holds pending entries and has not read for over 5 minutes: it is hung or dead. Its
entries are claimed by the other consumers after min-idle. To remove a dead consumer name from the
group, FIRST make sure its pending is zero (`XINFO CONSUMERS S G`; let a live consumer
XAUTOCLAIM them), THEN `XGROUP DELCONSUMER S G <name>` (the janitor role's `deregister` refuses
otherwise): DELCONSUMER discards the consumer's pending entries and they are never redelivered.

## StreamsDeadLetters
Entries exceeded the delivery cap or the handler rejected them. Each dead-letter entry carries
`orig_id`, `orig_stream`, `group`, `reason`, `deliveries` and the payload as `orig.<field>`.
Inspect `XRANGE dlq:X - + COUNT 20`. Fix the cause, then re-enqueue by hand with a NEW XADD
carrying the same `idem` (the effect store dedups if the effect had landed) and remove the
dead letter with `XDEL` as admin only after the re-enqueue succeeded. A crash between the
dead-letter XADD and the XACK of the original can produce two dead letters for one `orig_id`: dedup by it.
