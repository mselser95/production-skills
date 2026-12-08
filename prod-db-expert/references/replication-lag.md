<!-- sql-parse -->
# Replication lag: diagnose a standby or replica that is behind

Same procedure as `SKILL.md`: evidence, ONE primary cause, cheapest fix, proof. PostgreSQL first (streaming replication); MySQL and MongoDB at the end, only where a file already grounds them. `seen:` = produced on the pinned image (PostgreSQL 18.7, one container, a primary and a streaming standby on loopback, async, 2 CPUs); `doc:` = from the PostgreSQL 18 documentation, not run; numbers from the experiments are exact, durations only rank cases. The module ships no replica and no pooler (`SKILL.md`, gap reporting): a lag question on a deployment is a gap row for `prod-architect`'s card, and this file is the diagnosis once a replica exists.

## First: which lag, in which unit

"Lag" is three different things. Ask which one and where it is read:

| Lag | Meaning | Read it |
|---|---|---|
| Bytes behind | WAL the primary wrote that the standby has not yet written, flushed or replayed | on the PRIMARY: `pg_wal_lsn_diff(pg_current_wal_lsn(), <column>)` against `sent_lsn`, `write_lsn`, `flush_lsn`, `replay_lsn` of `pg_stat_replication` |
| Time behind (measured) | how long recent WAL took from being flushed on the primary to being written, flushed, replayed on the standby | `write_lag`, `flush_lag`, `replay_lag` in `pg_stat_replication` |
| Time since the last replayed transaction | `now() - pg_last_xact_replay_timestamp()` on the standby | DO NOT use as lag: it grows on an idle primary |

```sql
-- on the primary: one row per standby; the four byte gaps say WHERE the pipeline is stuck
SELECT application_name, state, sync_state,
       pg_wal_lsn_diff(pg_current_wal_lsn(), sent_lsn)  AS unsent_bytes,
       pg_wal_lsn_diff(sent_lsn, write_lsn)             AS sent_not_written,
       pg_wal_lsn_diff(write_lsn, flush_lsn)            AS written_not_flushed,
       pg_wal_lsn_diff(flush_lsn, replay_lsn)           AS flushed_not_replayed,
       write_lag, flush_lag, replay_lag, reply_time
FROM pg_stat_replication;
```
```sql
-- on the standby
SELECT pg_is_in_recovery() AS in_recovery, pg_last_wal_receive_lsn() AS received, pg_last_wal_replay_lsn() AS replayed,
       pg_wal_lsn_diff(pg_last_wal_receive_lsn(), pg_last_wal_replay_lsn()) AS received_not_replayed,
       now() - pg_last_xact_replay_timestamp() AS since_last_replayed_xact;
SELECT status, written_lsn, flushed_lsn, latest_end_lsn, last_msg_receipt_time, slot_name, sender_host FROM pg_stat_wal_receiver;
```

Reading rules, each one seen on the pinned server:
- The three time columns are samples taken when the standby acknowledges WAL; they are NOT live. Seen: with replay paused and 19,256,584 bytes flushed but not replayed, `write_lag` and `flush_lag` stayed at about half a millisecond while `replay_lag` read 2.0 s; during a replay stall behind a standby query the column kept an old 0.4 s sample for six seconds while 4,226,760 bytes sat unreplayed, and only moved to 8.7 s when replay resumed. A small time value with a large byte gap means "stale sample": believe the bytes.
- The pipeline order is `sent` then `write` then `flush` then `replay`. Whichever gap is large names the stage: unsent (primary or network), sent-not-written (network or the standby's receiver), written-not-flushed (standby disk), flushed-not-replayed (the standby's replay: conflicts, a replay delay, single-threaded replay of a big transaction, I/O).
- `now() - pg_last_xact_replay_timestamp()` on a standby grows while the primary is idle. Seen: 14.5 s with nothing written, `replay_lag` 0.0006 s in the same moment. It is only meaningful while writes flow.
- A standby with no row in `pg_stat_replication` is not "lagging": it is disconnected. Check `pg_stat_wal_receiver` on the standby and the slot below.
- Monitor role (`doc:`, not run with the module's roles): the replication views show other sessions' details only to a superuser or a member of `pg_monitor`; read them as `app_monitor`, and expect empty or NULL columns from the app roles.

## Usual causes, in order of likelihood

1. A long query on the standby against a busy primary (recovery conflict). Evidence: bytes `flushed_not_replayed` grow in steps while a standby query runs; `pg_stat_database_conflicts` on the standby counts cancelled queries per cause (`confl_snapshot`, `confl_lock`, `confl_bufferpin`, `confl_tablespace`, `confl_deadlock`); the standby log says "canceling statement due to conflict with recovery". Seen: with `max_standby_streaming_delay = 8s`, `hot_standby_feedback = off`, a repeatable-read reader on the standby and a `DELETE` plus `VACUUM` on the primary, replay stalled for the delay (4.2 MB unreplayed), then the reader was cancelled (`confl_snapshot` = 1) and replay caught up with `replay_lag` 8.7 s. The settings are the trade: a long `max_standby_streaming_delay` (or `-1`) protects standby queries at the price of lag; `hot_standby_feedback = on` removes the SNAPSHOT conflicts that come from vacuum cleanup on the primary and instead delays that vacuum (seen: `VACUUM` then reported rows "dead but not yet removable" while the standby reader ran: table bloat on the primary is the bill). It does NOT remove the other causes (`doc:` replaying an `ACCESS EXCLUSIVE` lock from `LOCK` or DDL, a dropped tablespace, buffer-pin conflicts; a dropped database disconnects its standby sessions at once, whatever the delay). Seen with feedback on (`show hot_standby_feedback` = on) and `max_standby_streaming_delay = 3s`: a standby reader holding a table, a `LOCK TABLE ... ACCESS EXCLUSIVE` on the primary, and the reader was cancelled with "User was holding a relation lock for too long"; the counters read `confl_lock` = 1 and `confl_snapshot` = 0. Read the per-cause counters before choosing the lever. Fix by rule: reports that run long go to a dedicated standby with feedback on and a long delay; the standby that serves reads that must be fresh gets a short delay and accepts cancellations.
2. Replay cannot keep up with write volume: one process replays the WAL serially. Evidence: `flushed_not_replayed` grows steadily under a heavy write period, standby CPU or I/O saturated, `replay_lag` rises with the write rate and falls when it stops. Typical sources: a bulk load, a large `UPDATE`, index builds, full-page writes after a checkpoint. Fix: batch writes on the primary, throttle the job, give the standby faster storage; do not tune the receiver, it is not the bottleneck.
3. Network or sender side: `unsent_bytes` or `sent_not_written` large, `state` not `streaming` (`catchup`, `backup`), `reply_time` old. Fix the link; check `wal_sender_timeout` and `wal_receiver_timeout` against what the network does.
4. Replay deliberately delayed: `recovery_min_apply_delay` above 0 on the standby (a safety net, not a fault). Check the setting before anything else when lag is a suspiciously constant number.
5. Standby disk: `written_not_flushed` large, I/O wait high on the standby.
6. Disconnected standby and its slot (below): not lag but an outage with a growing bill on the primary.

## The replication slot: lag that fills the primary's disk

A physical slot keeps every WAL file the standby has not consumed. Seen: with the standby stopped, the slot showed `active = f`, `wal_status = reserved`, 59 MB retained after one big insert, `max_slot_wal_keep_size = -1` (unlimited) and `pg_stat_replication` returned no row. With `max_slot_wal_keep_size = '32MB'` and more writes, the primary logged "invalidating obsolete replication slot", the slot became `wal_status = lost`, `invalidation_reason = wal_removed`, and the standby failed with "can no longer access replication slot": it needs a new base backup. Evidence to read every time:

```sql
SELECT slot_name, slot_type, active, wal_status, safe_wal_size, invalidation_reason, inactive_since,
       pg_size_pretty(pg_wal_lsn_diff(pg_current_wal_lsn(), restart_lsn)) AS retained
FROM pg_replication_slots;
SHOW max_slot_wal_keep_size;
```

Rules: an inactive slot with a growing `retained` is the pager for disk-full on the primary; the choices are bring the standby back, or drop the slot (`pg_drop_replication_slot`) and rebuild the standby; a cap (`max_slot_wal_keep_size`) trades disk safety for a standby that may have to be rebuilt. Setting it is a server configuration change by the owner of the instance, never a fix applied from a session. `doc:` the settings `idle_replication_slot_timeout` (version 18) and `wal_keep_size` also bound retention; the pinned server showed `idle_replication_slot_timeout = 0` (off) and `wal_keep_size = 0`.

## What NOT to do

- Do not restart the standby or the primary "to clear" lag: replay restarts from the same position and a cancelled-query workload returns at once.
- Do not raise `max_standby_streaming_delay` to `-1` on a standby that must stay fresh, and do not turn `hot_standby_feedback` on without telling the primary's owner: the cost lands on the primary (bloat, `VACUUM` blocked).
- Do not read `replay_lag` alone, and never `now() - pg_last_xact_replay_timestamp()` on a quiet system.
- Do not drop a slot to "fix" a lag figure before the standby's owner agrees: the standby then needs a rebuild.
- Do not run `pg_wal_replay_pause()` on a standby that serves traffic to test a theory: it freezes reads at a past state until `pg_wal_replay_resume()`.
- Do not promote a lagging standby to "catch it up". Promotion ends replication and starts a new timeline. It first replays the WAL the standby had already RECEIVED (seen: replay paused, 64,232 bytes received, 0 of 1,000 new rows visible; after `pg_promote` all 1,000 were), so received-but-unreplayed lag is not lost. What is lost is every primary write the standby never received (seen: the old primary kept writing and held 1,500 rows against the promoted server's 1,000), and the old primary cannot follow the new timeline: started as a standby of the promoted server it logged "new timeline 2 forked off current database system timeline 1 before current recovery point". It must be rebuilt, or rewound with `pg_rewind` where its prerequisites hold (seen: `pg_rewind --dry-run` found the divergence point, then failed on a WAL file no longer on disk: do not count on it without checking).

## Proof of a fix

State the number that moved: the byte gaps before and after under the same write rate, `confl_*` counters over an equal window, `retained` of the slot. A lag figure from one sample proves nothing (the time columns are stale samples). Not measured here: synchronous replication (`sync_state`, commit waits on lag), logical replication and logical slots (`confirmed_flush_lsn`, apply workers), cascading standbys, a real network.

## Other engines (grounded only where a file already is)

- MySQL / MariaDB: `mysql.md`, "Replication lag from query shape": one big transaction applies as one unit, row-based replication without a primary key makes the replica scan per row, the applier is serial unless parallel workers are set; evidence `SHOW REPLICA STATUS` (`Seconds_Behind_Source` is coarse) and the per-worker applier table. The module ships no replica: documentation only.
- MongoDB: `mongo-ops.md` names replica-set behaviour (failover loss of `w: 1` writes, rollback, majority-commit latency, stale secondary reads, lag during an index build) as NOT run; this file adds nothing for it. Read the secondaries' replication status and the oplog window on a real set before advising, and say it was not measured.
