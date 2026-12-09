# Work-queue runbook

One section per alert in `alerts/streams.rules.yml` (heading = alert name, checked by
`scripts/cache-check.sh`). Commands run as `admin` on the host (`{ printf 'AUTH admin %s\n' "$(cat secrets/admin_password)"; printf '<command>\n'; } | valkey-cli --tls --cacert ... -h localhost`:
the password goes on the client's stdin, never on a command line and never in an environment variable). `G` = group, `S` = stream.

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
that is shrinking does not fire this alert. Blind spot: when the server cannot compute the group's lag (an operator
XDEL in its unread range) the lag series disappears and this alert goes silent for that group: StreamsLagUnknown reports it.

## StreamsPendingStuck
The group has had pending entries for 30 minutes and delivered NOTHING in that time: nobody claims or acks them.
The exporter exposes no oldest-pending age, and "pending > 0" alone is normal under load, so this alert needs pending to
stay above zero AND `redis_stream_group_entries_read` to stay flat. `XPENDING S G - + 20` shows id, owner, idle ms and
delivery count. If no consumer runs the claim loop (XAUTOCLAIM) nothing moves: start one. High delivery counts become
dead letters at the cap. The janitor cannot trim past the oldest pending entry, so a stuck entry also holds memory.

## StreamsGroupNoConsumers
A group has undelivered or pending entries and NO LIVE consumer: none is registered, or the smallest idle time of the
group's consumers is above 5 minutes (a live worker polls, even an empty read resets its idle). Consumer names are unique per
process start, so a restarted worker is a NEW name and the dead one stays registered: the registered count alone never
reaches zero, which is why the alert reads idle time. Start workers. The janitor's `sweep_consumers` removes names with no
pending entry and idle for an hour (default); a name that still holds pending entries is kept until a live consumer
claims them after min-idle (see StreamsConsumerStalled). A single worker inside one handler for over 5 minutes also
trips it (its idle does not reset mid-handler): raise the handler's time budget or add a second worker. Blind spot: its
lag leg is silent while the lag is unknown (StreamsLagUnknown); the pending leg still works.

## StreamsLagUnknown
The group exists (`redis_stream_group_last_delivered_id` is exported) but its `redis_stream_group_lag` series is not: the
server answers lag as nil after an XDEL tombstone in the group's unread range, or for a group created at an arbitrary id
mid-stream, and the exporter drops the series (observed in the live scrape). While it lasts StreamsBacklogLag,
StreamsEntriesLost (its lag term) and the lag leg of StreamsGroupNoConsumers cannot fire for that group. Find who ran
XDEL (ACL log, slow log; no shipped role has +xdel), and check by hand: `XINFO GROUPS S` and `XLEN S` against what the
producers wrote. The lag becomes valid again once the group has read past the deleted entry.

## StreamsNoGroup
A stream under `q:` has no consumer group: nobody consumes it and the janitor never trims it (no group means nothing is
known to be consumed). A producer with `+xadd` can create such a stream with a raw XADD (NOMKSTREAM is a client property,
not an ACL one). Create the group (`XGROUP CREATE S G $` as admin) or delete the stray stream.

## StreamsStreamAbsent
A stream declared in `observability/expected-streams.txt` has no series: it was deleted, never created, or is not in the
exporter's `--check-single-streams` list. The declared list is the ONE place to edit: add or remove a `q:<name>` line, run
`bootstrap/render-expected-streams.sh --write` to re-render the alert, and list the same stream (and its `dlq:` twin) in
the exporter flag; `scripts/cache-check.sh` fails when the rule, the list or the flag disagree.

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
otherwise): DELCONSUMER discards the consumer's pending entries and they are never redelivered. The periodic
`Janitor.sweep_consumers` does this for every name with no pending entry and a long idle, through the atomic server function
`sweep_consumer` (it refuses a consumer that holds pending entries or was active a moment ago). A worker must poll at least once per sweep idle
bound (an empty read counts) or it is swept while alive: harmless, its next read re-creates it. If the sweep raises `LibraryError`
(the library is absent, unversioned or of another version than `streamq.LIB_VERSION`) the janitor had no `library_loader`: load it as admin,
`FUNCTION LOAD REPLACE "$(cat conf/functions/streamguards.lua)"` (idempotent), or give the janitor a loader; nothing was deleted. See StreamsSweepStale.

## A consumer was deleted with pending entries
(Only reachable by a manual `XGROUP DELCONSUMER`, the janitor credential used directly, or a bug: the sweep itself cannot do it.) The deleted
consumer's pending records are gone for good: the entries sit below the group's last-delivered id, `>` and XAUTOCLAIM never return them, and the next
janitor trim removes them. Recovery, as admin: 1) pause the janitor (its trim and sweep); 2) note the id from before the deletion (the
group's last-delivered id at that time, or the oldest id the deleted consumer could hold: your handled-effects store tells which `idem` keys landed);
3) `XGROUP SETID <stream> <group> <that id>` (or `0` for a full replay): every consumer then re-reads everything after it, and the consumers' idempotency
(`idem` in the effect store's own transaction) absorbs the duplicates; 4) wait until lag returns to zero, then restart the janitor. If the entries were
already trimmed, re-enqueue them from the producers' record of truth with the same `idem`. SETID is a break-glass grant: no service role holds it.

## StreamsSweepStale
The janitor has not completed a consumer sweep for over 2h (`streams_janitor_sweep_last_success_timestamp_seconds`, from the janitor's own
`SweepMetrics`, job `streams-janitor`), or no such series is scraped. Read `streams_janitor_sweep_failures_total`: rising means sweeps run and
fail; flat means they do not run (the scheduler, the process) or are not scraped (`absent`). The usual cause is the server-side library:
`FCALL streamguards_version 0` as the janitor answers `Function not found` on a fresh volume or a replica that never got it, or another
number than `streamq.LIB_VERSION` after the file changed. The sweep refuses to run with a missing or foreign version (`LibraryError`, it
deletes nothing). Fix: `FUNCTION LOAD REPLACE "$(cat conf/functions/streamguards.lua)"` as admin (idempotent and atomic; the janitor cannot load by
ACL), or give the janitor a `library_loader` that does it with an operator credential. Other causes: the janitor's connection or credential
(`ACL LOG`), the idle bound below the floor (`ValueError`). Meanwhile dead consumer names pile up and the no-consumer alerts read them as
alive. Nothing is lost by the delay.

## StreamsSweepJanitorDown
A janitor's scrape target (`up{job="streams-janitor"}`) has been down for 10m. StreamsSweepStale cannot cover this alone: with several janitors, a dead one's
series disappears after the staleness window while another janitor's series keeps `absent()` false, so nothing fires for the dead one. Check the process
and its /metrics endpoint (the host serves `SweepMetrics.render()`), then its connection and credential (`ACL LOG`). If the janitor was retired on purpose,
remove its target from the scrape configuration; the alert does not fire for a target that is no longer configured.

## StreamsDeadLetters
Entries exceeded the delivery cap or the handler rejected them. Each dead-letter entry carries
`orig_id`, `orig_stream`, `group`, `reason`, `deliveries` and the payload as `orig.<field>`.
Inspect `XRANGE dlq:X - + COUNT 20`. Fix the cause, then re-enqueue by hand with a NEW XADD
carrying the same `idem` (the effect store dedups if the effect had landed) and remove the
dead letter with `XDEL` as admin only after the re-enqueue succeeded. A crash between the
dead-letter XADD and the XACK of the original can produce two dead letters for one `orig_id`: read them with
`streamq.dead_letters` (dedup by `orig_stream`, `group`, `orig_id`, first wins) or dedup the same way in your own reader,
and remove both with the XDEL.
