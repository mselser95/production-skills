# OpenSearch runbook

Every alert in `alerts/opensearch.rules.yml` links to the heading of the same name below. The monitoring certificate (CN=monitor, role `monitor`: statistics and snapshot listing, no document access) is enough for every READ command here:
`curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key https://127.0.0.1:$OS_PORT/<path>`. A write is done by the role that owns it (migrator, snapshot) or, for cluster repairs, with the security-admin certificate `secrets/os_secadmin_cert`; never as a shared superuser. `$OS_PORT` is the loopback port compose published for `opensearch` (`bash bootstrap/dc.sh port opensearch 9200`).

## OpenSearchDown
The exporter cannot reach the node over verified TLS, or the node is down.
1. `bash bootstrap/dc.sh ps` and `bash bootstrap/dc.sh logs --tail 100 opensearch`
2. `curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key https://127.0.0.1:$OS_PORT/_cluster/health`
3. A certificate that expired (the dev CA lasts 30 days: delete `secrets/` and re-run `bootstrap/security-init.sh`), an OOM kill (`docker inspect` shows OOMKilled: raise `mem_limit` and keep the heap at half of it) or a full disk.
Fix the cause, then watch `elasticsearch_clusterinfo_up` return to 1.

## OpenSearchExporterAbsent
Nothing is scraped, so every other alert is blind.
1. `bash bootstrap/dc.sh --obs ps` (is `exporter` up?) and `bash bootstrap/dc.sh --obs logs --tail 50 exporter`
2. Prometheus targets page: is the job present and the target healthy?
Fix the exporter or the scrape config. `absent()` fires for a missing target by design; it is never a metric the exporter would create.

## OpenSearchClusterRed
Red = a PRIMARY shard is not assigned: part of an index is unavailable.
1. `curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key 'https://127.0.0.1:$OS_PORT/_cluster/allocation/explain'` names the first unassigned shard and WHY.
2. `curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key 'https://127.0.0.1:$OS_PORT/_cat/shards?v&h=index,shard,prirep,state,unassigned.reason' | grep -v STARTED`
Common causes: the node holding the primary is down (bring it back), disk watermark reached (see OpenSearchDiskLow), a corrupt shard. If no copy exists, restore the index from the latest snapshot into a renamed index (README, restore drill) and rebuild from the source of truth: this index is a rebuildable search copy.

## OpenSearchClusterYellow
Yellow = every primary is assigned, a replica is not. Same first step as red: `_cluster/allocation/explain`.
On ONE node a replica can never be placed on the node that holds its primary, so any index with `number_of_replicas >= 1` stays yellow: the templates here use `auto_expand_replicas 0-1` to avoid that. On a cluster: a node left (wait for the delayed allocation timeout, 1m by default), the allocation filter excludes a node, or disk watermarks block placement.

## OpenSearchUnassignedShards
1. `curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key 'https://127.0.0.1:$OS_PORT/_cluster/allocation/explain?pretty'`: the `unassigned_info.reason` and the per-node `deciders` say why.
2. `curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key 'https://127.0.0.1:$OS_PORT/_cat/shards?v&h=index,shard,prirep,state,unassigned.reason' | grep UNASSIGNED`
Typical: `NODE_LEFT` (the node comes back, nothing to do), `ALLOCATION_FAILED` (retry with `POST _cluster/reroute?retry_failed=true`, operator rights), a decider `disk_threshold` (see OpenSearchDiskLow), `same_shard` on a one-node cluster (expected for replicas).

## OpenSearchHeapHigh
Sustained heap above 85 percent means the old generation cannot be freed: GC pauses grow and the parent circuit breaker will start rejecting requests.
1. `curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key 'https://127.0.0.1:$OS_PORT/_nodes/stats/jvm,breaker?filter_path=nodes.*.jvm.mem,nodes.*.breakers'`
2. Find what holds memory: too many shards (`_cat/shards | wc -l` against `cluster.max_shards_per_node`), a huge aggregation, fielddata on a text field (never enable it), a large bulk batch.
Fix: fewer, larger shards (rollover size in the ISM policy), smaller bulk batches, a bounded aggregation size, then more heap ONLY up to half of the container memory and never above ~31 GB (compressed object pointers).

## OpenSearchBreakerTripped
A breaker (`parent`, `request`, `fielddata`, `in_flight_requests`) refused work to avoid an OutOfMemoryError. The `breaker` label says which.
1. `curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key 'https://127.0.0.1:$OS_PORT/_nodes/stats/breaker?pretty'` shows limit, estimated size and tripped count per breaker.
2. `parent`: total heap pressure, see OpenSearchHeapHigh. `request`: a large aggregation (bound `size`, lower `search.max_buckets`). `fielddata`: someone aggregates or sorts on a text field (use the keyword field). `in_flight_requests`: bodies too large (`http.max_content_length` is 20mb here, send smaller bulks).
The client sees HTTP 429; it must back off and retry, never retry in a tight loop.

## OpenSearchDiskLow
Watermarks (conf/opensearch.yml): at 85 percent used no NEW shard is allocated to the node, at 90 percent shards are moved away, at 95 percent (flood stage) every index with a shard on the node gets `index.blocks.read_only_allow_delete`: writes fail with HTTP 429 `cluster_block_exception`.
1. `curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key 'https://127.0.0.1:$OS_PORT/_cat/allocation?v'` and `_cat/indices?v&s=store.size:desc`
2. Free space: lower retention in the ISM policy (a NEW migration, never an edit), delete old indices (`DELETE /<exact-name>`: wildcards are refused by `action.destructive_requires_name`), or grow the volume.
The block is NOT removed automatically on every version: see OpenSearchReadOnlyIndices.

## OpenSearchReadOnlyIndices
An index has `index.blocks.read_only_allow_delete` (the node hit the 95 percent flood stage) or `read_only`.
1. `curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key 'https://127.0.0.1:$OS_PORT/_all/_settings/index.blocks*?flat_settings=true'`
2. FIRST free disk (OpenSearchDiskLow). Only after usage is below the high watermark, clear the block with the security-admin certificate: `PUT /<index>/_settings {"index.blocks.read_only_allow_delete": null}`. Clearing it while the disk is still full makes the node set it again within a minute.
Indices moved to the `retain` state by the ISM policy are read-only ON PURPOSE (`index.blocks.write`); this alert counts only the read-only-allow-delete and read-only blocks reported by the exporter, so a retain-state index does not page.

## OpenSearchBulkRejections
The `write` pool (bulk and single-document indexing) queue is full: the node cannot index as fast as clients send. Rejected requests return HTTP 429 `es_rejected_execution_exception`.
1. `curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key 'https://127.0.0.1:$OS_PORT/_cat/thread_pool/write?v&h=node_name,active,queue,rejected'`
2. Causes: bulk batches too large or too many concurrent bulkers, a merge or GC storm (check OpenSearchHeapHigh), a slow disk.
Fix: clients retry 429 with exponential backoff and jitter (CLIENT.md), batch 5 to 15 MB per bulk, fewer concurrent writers; raising `thread_pool.write.queue_size` only hides the overload.

## OpenSearchSlowSearch
1. The search slow log (thresholds in schemas/app-orders.settings.json: 1 s info, 2 s warn) names the slow queries: `bash bootstrap/dc.sh exec opensearch sh -c 'ls /usr/share/opensearch/logs'` (the logs are a tmpfs, ship them).
2. Re-run the query with `"profile": true` and compare with gates/expect: a leading wildcard, a script, a deep `from`, an aggregation over a text field or a missing filter each show up as a different Lucene query type.
3. Many tiny shards or a hot node: `_cat/shards`, `_cat/nodes?v&h=name,cpu,heap.percent`.
Fix the query (the query gate in gates/ forbids the known bad shapes), not the timeout.

## OpenSearchSnapshotStale
The daily snapshot did not run or failed.
1. `curl --cacert secrets/os_ca --cert secrets/os_monitor_cert --key secrets/os_monitor_key 'https://127.0.0.1:$OS_PORT/_snapshot/fs-local/_all?pretty'`: last state and failures; the repository itself: `POST _snapshot/fs-local/_verify` (snapshot user).
2. Run one by hand with the snapshot user (README, "Backup and restore drill"), then check the repository directory has space and the user that owns it is 1000.
This index is a rebuildable search copy, but rebuilding is slow: a recent snapshot is the fast path. The freshness here is the PROOF the job runs, not just that a file exists.

## OpenSearchSnapshotFailures
`GET _snapshot/fs-local/<name>` lists `failures` per shard with the reason (a shard relocating, a full repository, a permission error on the directory). A PARTIAL snapshot is never restored from without checking which shard is missing. Take a new snapshot once the cause is fixed, run the restore drill against it, then delete the partial one.

## OpenSearchCollectorStale
The exporter process is up but reading the cluster fails, so every other metric is stale.
1. `bash bootstrap/dc.sh --obs logs --tail 50 exporter` (403 = the monitor role lacks an action, x509 = certificate or CA).
2. Compare with OpenSearchDown: if the node is fine, the monitoring certificate probably expired.

## Queries cut off or timing out
Not an alert: the first checks when a client reports a search that returned partial hits or an error after about 30 or 60 seconds.
1. Which limit fired? `search.default_search_timeout` (30 s) is SOFT: the answer is HTTP 200 with `"timed_out": true` and fewer hits than exist. `search.cancel_after_time_interval` (60 s) is HARD: the request fails and its tasks are cancelled. A client that does not read `timed_out` is silently using a partial answer.
2. Read the effective values (the node file `conf/opensearch.yml` is the default; a `persistent` cluster setting overrides it): `curl ... "https://127.0.0.1:$OS_PORT/_cluster/settings?include_defaults=true&flat_settings=true&filter_path=*.search.default_search_timeout,*.search.cancel_after_time_interval"`.
3. Find the query: search slow log (`index.search.slowlog.threshold.query.warn` 2 s) and `GET _tasks?actions=*search*&detailed`. Fix the query (filters first, no leading wildcard, bounded aggregations: `search.max_buckets` 10000) before raising any limit.
4. A legitimate long reader (restore drill, an export, a reindex) passes its OWN bound per request: body `"timeout"` and URL `cancel_after_time_interval`. Never raise the cluster default for one actor.
