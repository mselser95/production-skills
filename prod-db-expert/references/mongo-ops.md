# MongoDB operations evidence (8.0.34)

Depth for `mongo.md`: what to read on a live server, what each read costs, who may run it, and what was NOT run. `seen:` = produced on the pinned image (one-member replica set, tmpfs, 2 CPUs; the role checks on a
second authenticated one-member set); counts are exact, milliseconds only rank cases.

## Playbook I: find the slow operations and the unused indexes

Symptom: latency complaints with no named query, "which indexes can we drop", "what is running right now".
Evidence, cheapest first:
1. Slow-query log and profiler. The module's level 1 / 100 ms (`mongo.md`). Seen: an entry in `<db>.system.profile` carries `op`, `ns`, `command`, `keysExamined`, `docsExamined`, `nreturned`, `planSummary` (`COLLSCAN`, `IXSCAN { ... }`),
   `queryHash`, `planCacheShapeHash`, `planCacheKey`, `queryShapeHash`, `queryFramework`, `millis`, `planningTimeMicros`, `cpuNanos`, `responseLength`, `numYield`, `locks`, `readConcern`, `writeConcern`, `appName`, `client`, `user`, `ts`; the log line (`msg: "Slow query"`) carries the same set under `attr` plus `durationMillis`, `workingMillis`, `queues`. Group by `queryHash` (or `queryShapeHash`), not by text: one shape, many literals.
   Read `docsExamined / nreturned`, then `planSummary`, then `numYield` and `locks` for waiting. A `getmore` entry belongs to a cursor of an earlier `find`.
   Cost and limits: `system.profile` is capped (1 MB by default): at level 2, 6000 finds left 537 entries, so level 2 keeps minutes of history on a busy server, not hours. Level 2 cost 0.30 to 0.40 ms per find against 0.23 to 0.25 ms with the profiler off
   (tiny indexed reads: the relative cost is large because the work is small). Use level 1 with a threshold; level 2 only for a bounded capture window, owner's decision.
2. `$currentOp` for what is running now (`db.getSiblingDB("admin").aggregate([{ $currentOp: { allUsers: true, idleConnections: false } }, { $match: { ... } }])`). Seen on a 100k-document scan: `type`, `op`, `ns`, `secs_running`, `microsecs_running`,
   `planSummary`, `numYields`, `waitingForLock`, `locks`, `opid`, `command` (with `comment` if the client set one: tag your queries), `client`, `appName`. `db.killOp(opid)` returned ok. One `$currentOp` call took 0.6 ms on an idle server; poll at seconds, not
   in a loop; a client tag (`comment`) is how you find a specific caller.
3. `$indexStats` per collection (`db.coll.aggregate([{ $indexStats: {} }])`: `name`, `accesses.ops`, `accesses.since`, `spec.hidden`). Seen: 0.7 ms per call. `accesses.ops` counts uses by the planner for a real query, and:
   - an index that only lost the plan trial is not counted: two candidate indexes, one query: the winner +1, the other 0, so a useful second index can sit at 0;
   - `explain` (both `queryPlanner` and `executionStats`) does NOT count; `hint` does; the `_id_` index showed 0 on a collection nobody read by `_id`;
   - the window is `accesses.since` (index creation or process start): counters reset on restart, so a restart ten minutes ago makes every index look unused (a restart was not run here: tmpfs data does not survive one);
   - an index that exists for a unique constraint or a TTL is enforced on every write whatever its read count says (reasoning, not run); a month-end job leaves no trace in a 3-week window.
   Drop only after a window that contains every periodic job, with `hideIndex` first and the old definition saved (`getIndexes()`).
4. Sizes: `db.coll.aggregate([{ $collStats: { storageStats: {} } }])` (`size`, `storageSize`, `totalIndexSize`, `indexSizes`, `count`, `avgObjSize`; on a time-series collection read `system.buckets.<name>` too, `mongo-schema-writes.md`). Seen: 4.5 ms per call on 200k
   documents; `validate({ full: false })` 561 ms and `validate({ full: true })` 755 ms on the same collection: it reads the collection, so run it on a secondary or off peak.
5. A bounded server-side default: `defaultMaxTimeMS` (module README). Seen on an authenticated set with it at 1500 ms for `readOperations`: a find and an aggregate running 11 s aborted at 1.5 s with `MaxTimeMSExpired`; an explicit `maxTimeMS(60000)`
   overrode it; a user whose role holds `bypassDefaultMaxTimeMS` on `{ cluster: true }` ran 11 s; a slow `updateMany`, `$merge` and `$out` were not limited. On a set with AUTHORIZATION OFF the same parameter aborted nothing (a 7 s find completed): a
   local test without auth proves nothing about it.
Roles (seen, authenticated set): `clusterMonitor` reads `<db>.system.profile` (1 document), runs `$currentOp` with `allUsers`, `$indexStats` and `$collStats` on a collection, and cannot read the collection's documents (Unauthorized). The `read` role runs
`$collStats` but gets Unauthorized on `$indexStats` and on `system.profile`; `readWrite` also cannot read `system.profile`. So the module's `monitor` user is the right identity for this playbook; the app roles are not.
Fix: slow shapes go to Playbooks A-C; unused indexes: hide, wait a full cycle, drop; a missing deadline: set `maxTimeMS` per call.
Prove: after the change the same shape's `docsExamined / nreturned` and `millis` in the profiler, and `$indexStats` showing the new index used and no newly idle one.
Do not: judge an index by "0 since restart"; leave the profiler at level 2; run `validate` or a full-scan `$collStats`-style audit on a busy primary; kill an operation you did not identify by `ns` and `comment`.

## Not run here (needs a cluster or sharding; evidence to collect, not findings)

- Replica-set behaviour: failover loss of `w: 1` writes, rollback, majority-commit latency, stale secondary reads, replication lag during an index build or a TTL wave. Collect: `rs.status()` (member `optimeDate` gap), `db.getReplicationInfo()`, `serverStatus().metrics.repl`,
  profiler `writeConcern` / `readConcern` fields, and a controlled step-down in a staging set.
- Sharding: shard-key choice and cardinality, jumbo chunks, scatter-gather reads, balancer impact, `$lookup` / `$group` across shards, covered queries needing the shard key. Collect: `sh.status()`, `db.coll.getShardDistribution()`,
  explain `shards` entries with per-shard `nReturned` and a `SHARD_MERGE` / `SINGLE_SHARD` stage, chunk counts and sizes in `config.chunks`. Without a topology fact this skill reports a gap row (`mongo.md`).
- Loaded-server costs: profiler level 2 on a busy primary, a TTL backlog of millions, an index build under traffic, `$currentOp` polling at scale. The figures above are single-client, idle-machine costs.
- Restart-dependent facts: `$indexStats` after a restart; `ttl` metrics across restarts.
- Atlas-only features (search, vector search) and encryption at rest or auditing, not in the Community image.
