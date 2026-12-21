# DB template gaps vs prod-db-expert (audit b18, read-only, origin/master + b16 branches)

Scope: prod-db-expert on master covers PostgreSQL + MongoDB only (SKILL.md:12-13, mongo.md). Other engines are
read from the unmerged branches (b16/core = pooling/partitioning/joins; b16/e1 = mysql, clickhouse, sqlite;
b16/e2 = cassandra, opensearch). NO expert reference exists for sqlserver on any branch.
Paths below are relative to prod-new/modules/db-<engine>/ unless stated. S=SHIPPED P=PARTIAL A=ABSENT N=N/A.
"A" means grep of the module found nothing; line refs only where I read the line.

## Capabilities the expert relies on (13)
C1 slow-query evidence (log/profiler/Query Store/query_log; auto_explain for PG)  C2 workload statistics
C3 lock visibility (+alert)  C4 per-role/server statement + lock timeouts  C5 least-privilege monitor role
C6 backup mechanism  C7 restore proof (a restore into a throwaway target, compared)  C8 backup-stale alert
C9 replication/replica lag (alert + something to lag)  C10 connection ceiling / pooler  C11 bloat/vacuum/compaction signal
C12 migration safety (lock/rewrite lint, one-change files)  C13 plan/explain gate on hot queries

## Matrix (cell = status + evidence)
| Cap | postgres | mongo | mysql(MariaDB) | sqlite | clickhouse | cassandra | opensearch | sqlserver |
|---|---|---|---|---|---|---|---|---|
| C1 | P db/conf/postgresql.conf:49 log_min_duration 250ms; no auto_explain | S conf/mongod.conf operationProfiling slowOp 100ms | S conf/settings.table slow_query_log, long_query_time 0.5; alert MysqlSlowQueries | P no slow log; SqliteBusyErrors only | S conf/config.d/10-hardening.xml:76-81 query_log TTL 30d | P bootstrap/trace-queries.sh (gate only), no slow log | S schemas/app-orders.settings.json:19 slowlog; alert OpenSearchSlowSearch | S bootstrap/20-database.sql:7 Query Store ON; alert MssqlQueryStoreOff |
| C2 | S postgresql.conf:25-28 pg_stat_statements, track_io_timing; bootstrap/20-extensions.sql:3 | P profiler only | S performance_schema ON (settings.table) | A | S query_log + part_log (xml:76-87) | P jmx_exporter.yml metrics only | P slowlog only | S Query Store |
| C3 | P postgresql.conf:41 log_lock_waits; alerts Deadlocks, LongRunningTransaction; no lock-wait alert | A no alert, no lock runbook step found | S alert MysqlRowLockWaits; innodb_lock_wait_timeout=10 | P busy_timeout; alert SqliteBusyErrors | N | N | N | S alerts MssqlBlocking, MssqlDeadlocks; RCSI 20-database.sql:5 |
| C4 | S bootstrap/roles.sql:98-119 statement/lock/idle-in-tx per role | A no maxTimeMS / no role limit | P only wait_timeout 600, innodb_lock_wait_timeout; no max_statement_time per account | S pragmas.sql busy_timeout 5000 | S conf/settings.table profiles: max_execution_time 10-30 s, memory, rows_to_read | P guardrails (tombstone, batch, partition) not time limits | A no search timeout / per-role limit found | A no LOCK_TIMEOUT, no resource governor found |
| C5 | S roles.sql:40,53 app_monitor + pg_monitor | S bootstrap/10-roles.js:23 clusterMonitor + read local | S bootstrap/10-roles.sql:60-61 PROCESS, REPL CLIENT, perf_schema SELECT | N | S monitor_p readonly 5 s | S conf/grants.table monitor role | S conf/permissions.json:140 monitor | S bootstrap/10-server.sql:8 VIEW SERVER STATE |
| C6 | A no backup, no WAL archive, no wal_level (grep backup/basebackup/archive: 0 hits) | P observability/RUNBOOK.md:36-46 mongodump text only | S bootstrap/backup.sh (mariadb-backup, hot) | S backup/backup.sh | S bootstrap/backup.sh (BACKUP ... Disk) | S bootstrap/backup.sh (nodetool snapshot) | S migrations/0006_snapshot_repository.json, schemas/snapshot-repo.json | S bootstrap/backup.sh:2-8 CHECKSUM+COMPRESSION |
| C7 | A | S scripts/mongo-live.sh:94-98 dump+oplog -> restore (needs docker+mongo) | S scripts/mysql-live.sh:184-205 hot restore into 2nd server, counts+CHECKSUM TABLE (needs docker) | S backup/restore-drill.sh:2-21 integrity+fk+counts, hermetic | S scripts/clickhouse-live.sh (needs server) | S bootstrap/backup.sh:4,32 restore into fresh keyspace (needs server) | S gates/restore_drill.py (needs server) | S scripts/sqlserver-live.sh:162-172 VERIFYONLY+RESTORE+checksum (needs server) |
| C8 | A | A | A (no MysqlBackupStale in alert list) | S SqliteBackupStale | S ClickHouseBackupStale/Failed | S CassandraBackupStale/MetricAbsent | S OpenSearchSnapshotStale/Failures | S MssqlBackupStale |
| C9 | P alert PostgresReplicationLagHigh (postgres.rules.yml:57) but no replica, no slot, no wal_level in conf | S alert MongoReplicationLag (rs0, 1 node) | P binlog ROW sync_binlog=1 (settings.table), monitor has REPL CLIENT; no lag alert, no replica | N | A (module states no replication) | P alerts HintsBacklog, DroppedMutations; one node; RF3 only in README:63 | P Yellow/Unassigned alerts; auto_expand_replicas 0-1 | A no AG/log shipping, no alert |
| C10 | P alert PostgresTooManyConnections (rules.yml:47); no pooler, max_connections left default | P alert MongoConnectionsHigh | P alert MysqlConnectionsHigh; max_connections 100; monitor MAX_USER_CONNECTIONS 3 (roles.sql:58) | N | P max_connections 512, max_concurrent_queries 64 | N | N | A |
| C11 | P alert PostgresDeadTuplesHigh (rules.yml:89), log_autovacuum_min_duration 1s (conf:50); no pgstattuple | P alert MongoCacheFull | A no InnoDB history-list / purge-lag alert | S SqliteFreelistBloat, SqliteWalGrowing | S TooManyParts, MergesSaturated, InsertsDelayed | S PendingCompactions, TombstonesScanned, LargePartition | P ISM policy (schemas/app-orders.ism.json) no segment/merge alert | P MssqlLogSpaceHigh; no index fragmentation/ghost cleanup signal |
| C12 | P roles.sql:110 migrator lock_timeout 5s; no lint, no migrations dir | P migrations/0001_items.js, README | P one-statement forward-only files; no ALGORITHM/LOCK lint found | P bootstrap/migrate.py | S bootstrap/migration_policy.py:79,117-141 destructive gate | S migrate.sh + cqlclass.py, migrations/destructive | S bootstrap/migrate.py + conf/migration-limits.json | S bootstrap/migration_policy.py |
| C13 | A no explain gate | S gates/explain-check.js | S gates/plan_check.py | S gates/explain-check.py | S gates/plan_check.py | S gates/query_check.py + 7 negatives | S gates/query_gate.py, query_lint.py | A |

Counts (13 caps): postgres S3 P6 A4 N0 | mongo S5 P5 A3 | mysql S7 P4 A2 | sqlite S6 P3 A1 N3 |
clickhouse S10 P1 A1 N1 | cassandra S7 P4 N2 | opensearch S7 P3 A1 N2 | sqlserver S8 P1 A4.

## Ranked gaps
### Money / data loss
1. postgres: NO backup, NO restore proof, NO backup-stale alert. Expert: SKILL.md "Prove it" and RUNBOOK culture; every sibling module ships backup+drill. Module: ABSENT (no backup/archive/wal_level hit anywhere in db-postgres). Smallest change: db/bootstrap/backup.sh (pg_basebackup or pg_dump as a REPLICATION/pg_read_all_data role) + restore drill into a throwaway cluster + PostgresBackupStale/Failed alert and RUNBOOK sections, copying the mysql/clickhouse pattern. Hermetic gate: parity-check style static case (script exists, alert in required-metrics, mutation removes it -> RED); the drill itself needs a running server.
2. mongo: backup is prose only (observability/RUNBOOK.md:36-46); drill exists only in mongo-live.sh:94-98 (needs docker); NO MongoBackupStale alert; expert (mongo.md:50) lists "backup and restore drills for Mongo" as a gap row. Change: bootstrap/backup.sh + backup role + alert + metric in required-metrics.txt. Hermetic: static check that script/role/alert exist; restore proof needs a server.
3. mysql: backup.sh + live restore drill exist, but NO MysqlBackupStale alert (all 5 other backup-capable engines have one). Change: backup stamp metric + alert + promtool test in observability/alerts/mysql.rules*.yml. Hermetic: promtool rule test (already the pattern) + required-metrics parity. No server needed.
4. mongo: no per-role/op time limit (no maxTimeMS convention, 10-roles.js has no limits). postgres/clickhouse ship them. Change: document + enforce via CLIENT.md and a check; MongoDB has no per-role timeout so smallest real fix is a `defaultMaxTimeMS` cluster parameter in init + settings readback. Needs server to prove the effect; static check can prove the init line exists.
5. mysql: no per-account statement limit (settings.table has only wait_timeout, innodb_lock_wait_timeout; roles.sql:58 limits only monitor connections). Change: `max_statement_time` global or per-user (MariaDB) + settings.table row; hermetic check reads settings.table; live readback needs server.
6. opensearch and sqlserver: no query time limit (A); sqlserver also no LOCK_TIMEOUT (migration_policy.py/roles). Change: `search.default_search_timeout` (cluster row) / `SET LOCK_TIMEOUT` in role-scoped login or app contract + settings.table rows.
7. replication lag: postgres alert exists with nothing to replicate (no wal_level=replica, slots, hot standby; postgresql.conf has none) -> alert is unprovable (vacuity); mysql no lag alert though binlog+REPL CLIENT shipped; sqlserver nothing. Change: postgres, add wal_level/max_wal_senders settings + a compose overlay with one standby; or label the alert N/A for single-node. Needs a server to prove lag ever fires.
### Diagnosability
8. postgres: no auto_explain, no pgstattuple, no pg_trgm, no hypopg (expert's own gap list, SKILL.md:117); module loads only pg_stat_statements (postgresql.conf:25). Change: shared_preload_libraries += auto_explain with log_min_duration (note log_parameter_max_length=0 policy), CREATE EXTENSION pgstattuple. Hermetic: conf grep in db-bootstrap-test; effect needs server.
9. postgres: no explain gate on hot queries (mysql/clickhouse/sqlite/cassandra/opensearch/mongo all ship one). Needs a schema + queries dir first (module has no migrations).
10. postgres: no lock-wait alert (only deadlocks + long tx). Change: PostgresLockWaitsHigh from pg_locks exporter collector + promtool test. Hermetic via promtool.
11. mongo: no lock/slow-op alert, no profiler-size/ttl policy (system.profile is capped 1 MB by default, undocumented in module).
12. sqlserver: no plan/query gate (no gates/ dir); mysql: no InnoDB purge-lag signal.
13. cassandra: no slow-query log (only TRACE gate); opensearch/cassandra/sqlite lack workload-digest evidence (C2 P/A).
### Hygiene
14. postgres connection ceiling left at server default and no pooler (expert b16/core connection-pooling.md:3 says "ships no pooler" = gap row, consistent but unclosed).
15. postgres migration lint for locking DDL: expert (locks-vacuum-bloat.md "Safe-by-shape DDL") advises NOT VALID/CONCURRENTLY; nothing in the module checks it (clickhouse/sqlserver/cassandra have a migration_policy). Change: a small policy script + negative fixtures; hermetic.

## Contradictions (expert says X, module does Y)
a. mongo: mongo.md:16 "profiler ... not enabled by the module" vs conf/mongod.conf `operationProfiling: mode: slowOp, slowOpThresholdMs: 100`. Expert is stale; fix the reference (and mention system.profile cost).
b. mysql (b16/e1 mysql.md:15) calls log_queries_not_using_indexes "default OFF; noisy" while settings.table ships it ON; expert acknowledges at "What the module ships" but gives no advice on the noise (tune min_examined_row_limit) -> a template setting the expert half-disowns.
c. postgres: SKILL.md:12 pins "PostgreSQL 18 ... Timescale 2.32.1 variant"; SKILL.md:27 says prefer EXPLAIN with parameters while module forces log_parameter_max_length=0 (consistent, deliberate) but the module ships ReplicationLagHigh alert while SKILL.md:44 step 7 says "the module has no replica or pooler (gap)": alert without a replica = contradiction in module vs its own expert.
d. b16/e1 clickhouse.md "What the module ships": no Keeper/replication; but the expert advises ReplicatedMergeTree/system.replicas generically -> marked unvalidated, acceptable.

## Reverse list (template ships, expert silent or contradicting)
- sqlserver: whole module (Query Store, RCSI, CHECKSUM backups, blocking/deadlock alerts, PRACTICES.md) has NO expert reference on master or any b16 branch; SKILL.md:12-13 lists only PG and Mongo.
- postgres: xid-wraparound alerts (rules.yml:67,79), WAL-directory alert (:148), checkpoints-requested (:122), temp-files alert (:136): the expert mentions temp files/log_temp_files only; no wraparound or WAL guidance in locks-vacuum-bloat.md.
- postgres: Timescale variant (compose.timescale.yml, postgresql.timescale.conf) referenced in analytics.md; fine. TLS1.3-only, scram, pg_hba: expert silent (security out of scope, ok).
- mysql: log_slow_verbosity=query_plan, binlog sync_binlog=1, innodb_flush_log_at_trx_commit=1 durability rows: expert mentions as list only, no advice on trade-offs.
- clickhouse: quotas (q_app_rw/q_app_ro) and ttl_min_days 30 schema rule (settings.table): expert mentions profiles, not quotas.
- cassandra: guardrails + `denials.table` (ALLOW FILTERING off etc.): expert covers; MV disabled (materialized_views_enabled false) contradicts any expert advice to use materialised views if b16/e2 views-and-materialisation says so (not verified).
- opensearch: ISM rollover/retention (30 GB/30 d, delete 365 d) and read-only-after-30d: expert silent on retention deletion risk.
- sqlite: SqliteIntegrityStale (quick_check cadence) and mmap/journal_size_limit pragmas: expert covers pragmas, not integrity cadence.

## Not checked
- Did not run any selftest, live script, or promtool; every "SHIPPED" is from reading files, not from execution; selftest case labels were NOT read (I did not learn what each gate proves, only that artefacts exist). A SHIPPED alert may be vacuous (e.g. postgres lag alert with no replica).
- Not read: mongo compose/exporter details, cassandra/opensearch RUNBOOKs, sqlserver PRACTICES.md in full, opensearch search-timeout (may exist in settings.table; I grepped only slowlog/timeouts in conf), cassandra read_request_timeout (not found in settings.table by grep; may be in cassandra.yaml defaults).
- b16/core partitioning.md and join-strategies.md were listed but not read (no template capability: no engine ships partitioned tables except clickhouse PARTITION BY toYYYYMM in migrations/0001_events.sql and cassandra/opensearch by design; postgres ships no partitioned table or pg_partman = partitioning ABSENT for postgres/mysql/mongo).
- analytics, indexing, plan-reading, query-rewrites, views refs on master read only by heading; no index-usage/bloat view is shipped in postgres (ABSENT) but I did not enumerate each reference's SQL.
- Per-engine b16 references were read only through their first ~14 lines ("What the module ships") plus targeted greps.
