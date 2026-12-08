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
The server REFUSES to start with `Bad file format reading the append only file` when the AOF tail is truncated
(`aof-load-truncated no`, a deliberate choice: the default would start and drop the tail silently). Do not delete
the volume. Copy the volume first, run `valkey-check-aof --fix` on the COPY (it truncates to the last valid command and
reports how many bytes go), inspect, then replace the file; the entries in the cut tail are lost, producers
re-send with the same `idem`. If the volume is lost the queue is lost: producers must re-enqueue from their own record of truth.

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
`redis_stream_group_lag` (entries added, not yet delivered to the group) stayed above 100 for 15 minutes and is
still growing: consumers are down or slower than the producers. `XINFO CONSUMERS S G` for each consumer's `idle`;
scale consumers or fix the handler. Entries are safe: the janitor never trims undelivered entries. A large backlog
that is shrinking does not fire this alert.

## StreamsPendingStuck
The group has had pending entries for 30 minutes and delivered NOTHING in that time: nobody claims or acks them.
The exporter exposes no oldest-pending age, and "pending > 0" alone is normal under load, so this alert needs pending to
stay above zero AND `redis_stream_group_entries_read` to stay flat. `XPENDING S G - + 20` shows id, owner, idle ms and
delivery count. If no consumer runs the claim loop (XAUTOCLAIM) nothing moves: start one. High delivery counts become
dead letters at the cap. The janitor cannot trim past the oldest pending entry, so a stuck entry also holds memory.

## StreamsGroupNoConsumers
A group has undelivered or pending entries and zero consumers registered: every consumer was deregistered, or none ever
started. Start consumers. Consumer names are unique per process start, so a restarted worker is a NEW name; dead names are
removed by the janitor only after their pending is claimed (see StreamsConsumerStalled).

## StreamsNoGroup
A stream under `q:` has no consumer group: nobody consumes it and the janitor never trims it (no group means nothing is
known to be consumed). A producer with `+xadd` can create such a stream with a raw XADD (NOMKSTREAM is a client property,
not an ACL one). Create the group (`XGROUP CREATE S G $` as admin) or delete the stray stream.

## StreamsStreamAbsent
The stream named in the alert has no series: it was deleted, never created, or is not in the exporter's
`--check-single-streams` list. Edit the selector and the list to your streams.

## StreamsEntriesLost
A stream holds fewer entries than its groups still owe (undelivered + pending): entries were DELETED. Causes: a producer
(or any role with `+xadd`) ran `XADD ... MAXLEN`/`MINID`, a janitor trimmed blindly, or an operator ran XDEL. This is the
detection for the producer-trim residual (README, Security): the ACL cannot prevent it. Find the writer in the slow log and
ACL log, rotate the producer credential, and re-enqueue from the producers' own record of truth with the same `idem` keys;
`XPENDING S G - + 50` lists pending ids whose payload is gone (`XRANGE` returns nothing for them).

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
