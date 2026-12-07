# Cassandra runbook

Each heading below is the `runbook:` target of one alert in `alerts/cassandra.rules.yml` (lowercased alert name), except the
last three, which are procedures with no alert. Tools: `nodetool` over authenticated JMX (`bootstrap/dc.sh run --rm tools ...`,
helper `nt <user> ...` in `bootstrap/lib.sh`), `cqlsh` over TLS.

## CassandraScrapeFailing
The exporter cannot log in to JMX. Check the node is up (`nodetool statusbinary`), that `secrets/cassandra_exporter_config` carries the
current `jmx_monitor` password (re-run `bootstrap/tls-init.sh` rotates all of them and needs a restart), and the container log.

## CassandraExporterAbsent
No series at all: the exporter container is stopped or Prometheus does not scrape it. `docker inspect` the exporter, then the scrape config.

## CassandraRestarted
Uptime under 5 minutes. Read the last log lines for the reason (OOM kill: `docker inspect` State.OOMKilled; heap sizing; a config error).
A restart replays the commit log and refills caches; expect higher latency for a few minutes.

## CassandraTombstonesScanned
Reads walk many tombstones. Causes: deletes or TTL expiry inside a live partition, writing nulls, queue-like tables. Find the table in the
alert labels; `nodetool tablestats app.<table>` shows the tombstones per slice. Fixes belong in the model: bucket the partition by time so
expired data lives in whole sstables (TWCS), stop deleting inside a partition, never write explicit nulls. `gc_grace_seconds` only helps once
a compaction runs after it. At 10000 the read FAILS (`tombstone_failure_threshold`).

## CassandraLargePartition
A partition passed 50 MiB (`partition_size_warn_threshold`; the fail threshold is 100 MiB). `nodetool tablehistograms app.<table>` and
`nodetool toppartitions`. Add a time or hash bucket to the partition key in a NEW table (query first), dual-write, backfill, switch readers,
then retire the old table through the destructive lane. A bigger heap does not fix a bad key.

## CassandraPendingCompactions
Compaction cannot keep up. `nodetool compactionstats`, `nodetool tablestats`. Check disk throughput and `compaction_throughput`
(`nodetool setcompactionthroughput`), concurrent compactors and a strategy that fits the table (TWCS for time series, STCS elsewhere).
Do not raise throughput on a node that is also dropping mutations: it competes with the write path.

## CassandraDroppedMutations
Writes were dropped on the replica before they were applied (queue wait exceeded `write_request_timeout`). The node is overloaded: look at
GC, pending compactions, disk latency and hot partitions. Dropped mutations leave replicas inconsistent: run `nodetool repair -pr` on the
affected keyspace after the cause is gone (at 3+ nodes; on one node there is no replica to repair from).

## CassandraHintsBacklog
Hints queue up for a replica that was down or slow. `nodetool statushandoff`, `nodetool listpendinghints`. Hints expire after
`max_hint_window` (3 h); beyond that the replica needs a repair, not hints.

## CassandraGcPausesHigh
Time in GC above 10 percent. Check heap use (`cassandra_jvm_heap_used_bytes` against the max), large partitions, large batches
(`batch_size_warn_threshold`) and wide `IN` lists. Raising the heap past about half the container memory starves the page cache and off-heap
structures; the container here is 1.5 GiB with a 512 MiB heap on purpose.

## CassandraDataLoadHigh
Disk. Compaction needs free space (up to the size of the largest sstables being merged; STCS can need 50 percent). `nodetool tablestats`, `df`
inside the volume. Expire data with TTL on TWCS tables, add a node, or grow the volume. Snapshots hold hard links: `nodetool listsnapshots`,
`nodetool clearsnapshot` (an `auto_snapshot` is taken before every DROP/TRUNCATE and is never cleared by itself).

## CassandraNodesDown
The failure detector marks a peer down. `nodetool status`, then the peer's own log. At RF=3 with LOCAL_QUORUM one node down is tolerated; two are not.

## CassandraReadRepairHigh
Reads find replicas disagreeing and repair them in the foreground. Replicas diverge after dropped mutations, long outages or skipped repairs. Run
`nodetool repair -pr` on every node within `gc_grace_seconds` (10 days here) and find the cause of the divergence first.

## CassandraRequestTimeouts
Coordinator timeouts. Correlate with tombstones, large partitions, GC and pending compactions; use `TRACING ON` for a slow query (`bootstrap/trace-queries.sh`).

## CassandraBackupStale
`cassandra_backup_last_success_timestamp_seconds` is older than 25 hours. Run `bootstrap/backup.sh backup <id>` and read its output; the
restore drill (`backup.sh restore`) must also be run on a schedule, an untested backup is not a backup. Copy the `/backups` volume off the host.

## CassandraBackupMetricAbsent
The collector has never seen the file: no backup ran, or the operator's textfile collector does not read the backup directory.

## Schema disagreement
Symptom: `nodetool describecluster` lists more than one schema version, or DDL times out. Cause: concurrent schema changes (the runner
holds one lock and waits for agreement after each statement; a second tool changing schema defeats that). Wait a minute first; then
`nodetool describecluster` names the nodes on the odd version; restart those nodes one at a time (`nodetool resetlocalschema` as the last resort).
Never run DDL while versions disagree. No alert exists: the exporter has no numeric schema-version metric; the runner checks it itself.

## Keyspace replication drift
`app_migrator` holds ALTER on keyspace `app`, and Cassandra cannot split ALTER TABLE from ALTER KEYSPACE, so a person going around the runner with
cqlsh CAN change the replication (the runner's classifier refuses it, the permission does not). Detective control: `bootstrap/readback.sh replication`
must print `app 1` and `app_ledger 1` on this single node (the values pinned in `bootstrap/10-roles.cql`); the live run compares it before and after the probe
`bootstrap/alter-probe.sh`. Audit query for a running cluster: `SELECT keyspace_name, replication FROM system_schema.keyspaces;` compared with the pinned map, on a schedule.
Fix a drift with `ALTER KEYSPACE` as admin back to the pinned map, then `nodetool repair`.

## Read repair and repair
Anti-entropy repair is an operator duty at 3+ nodes: `nodetool repair -pr` on EVERY node within `gc_grace_seconds`, or deleted data can come
back. One node needs none.

## Pending compactions and TTL
TWCS tables drop whole sstables when all rows expire; do not run `nodetool compact` on them and do not raise `gc_grace_seconds` without a reason.
