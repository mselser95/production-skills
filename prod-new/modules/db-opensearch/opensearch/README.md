# OpenSearch unit

OpenSearch (Apache-2.0), a search and log-analytics engine. Pinned image: `image.lock` (3.10.1 by digest).

**What it is for:** full-text and structured search, filters, aggregations and log analytics over data that is written elsewhere.
**What it is NOT for:** the system of record. There are no multi-document transactions, no read-your-writes by default, and a
mapping is hard to change in place. The source of truth lives elsewhere and every index here MUST be rebuildable from it: the
snapshots in this unit shorten recovery, they do not make the index the owner of the data. `refresh_interval` is 5 s: a document
is searchable up to 5 s after the write returns, so the index is NEAR-real-time, never read-your-writes (use `?refresh=wait_for`
only where a test needs it; GET by id is real-time).

## Layout
- `compose.yml` single node (`discovery.type: single-node`), security plugin ON, TLS on REST and transport, heap 512m inside a 1g limit
  (heap = half of the container, never more), nofile/nproc ulimits, read-only root filesystem, loopback port. `compose.observability.yml` adds the exporter.
- `conf/opensearch.yml` + `conf/settings.table` (the one table of required settings: the hermetic check reads it against the parsed yml, the live script
  reads it back from the running node). Security rows the node does not expose (`plugins.security.*` is hidden from `_nodes/settings`) are proven by behaviour.
- `bootstrap/` `security-init.sh` (throwaway CA, certificates, random passwords, hashed internal users: all in `secrets/`, git-ignored, mode 0400), `security/*.yml`
  (roles: migrator = index admin for `app-*`, app_rw, app_ro, monitor, snapshot; mappings; `config.yml` with anonymous auth off), `migrate.py`, `dc.sh` (the only compose entry).
- `schemas/` index templates: explicit mappings, `dynamic: strict`, `keyword` for ids/enums/emails (exact, filter, sort, aggregate), `text` with an analyzer only for `notes`,
  money as integer minor units. 1 primary shard, `auto_expand_replicas 0-1`; rollover at 30 GB per primary or 30 days through an ISM policy, read-only after 30 days, deleted after 365.
  Shard sizing: aim for 10-50 GB per shard and fewer than ~20 shards per GB of heap; many tiny shards are the usual cause of heap pressure. `total_fields.limit` is 40 (mapping-explosion guard).
- `queries/` the hot queries; `gates/` the query gate (`query_gate.py`, `query_lint.py`, `expect/`, `negative/`).
- `observability/` rules, rules test, `required-metrics.txt`, `RUNBOOK.md`.

## Use
```
export OS_SNAPSHOT_DIR=$PWD/backups          # an existing directory you own
bash bootstrap/security-init.sh              # CA, certificates, passwords, hashed users (secrets/, never committed)
bash bootstrap/dc.sh up -d opensearch
bash bootstrap/dc.sh run --rm securityadmin  # loads roles and users with the admin certificate
python3 bootstrap/migrate.py --url https://127.0.0.1:$(bash bootstrap/dc.sh port opensearch 9200 | sed 's/.*://') \
  --ca secrets/os_ca --user migrator --password-file secrets/os_migrator_password
make check-fast   # hermetic static gate        make verify   # + selftest + promtool        make test   # live, needs Docker
```
Plain HTTP and anonymous requests are refused (HTTP 401 / connection error). Destructive wildcards (`DELETE app-*`, `_all`) are refused
(`action.destructive_requires_name`), and `action.auto_create_index` is an allowlist, so a typo in an index name is an error, not a new index.

## Backup and restore drill
`path.repo` declares the one directory an `fs` snapshot repository may use; migration 0006 registers `fs-local`. The `snapshot` user (not the
application) takes `PUT _snapshot/fs-local/<name>` and restores with `rename_pattern`/`rename_replacement` into `restore-*`; the drill then compares
the document count and a sha256 over the sorted `order_no` values of source and restored index (`scripts/opensearch-live.sh` runs it). A restore into
the original name needs the original closed or deleted: always restore beside, verify, then switch the alias. Snapshots are incremental per repository.
The freshness metric `elasticsearch_snapshot_stats_latest_snapshot_timestamp_seconds` feeds `OpenSearchSnapshotStale`.

## Query time limits
There is no equivalent for writes or bulk requests: neither setting below bounds an index, bulk, snapshot or restore call (a client timeout is the only bound there).
Both are dynamic cluster settings; this unit sets them in `conf/opensearch.yml` (the node default, pinned by `conf/settings.table`, read back live). A `persistent`
cluster setting overrides the file, so the live script also reads the effective cluster view. Official docs, search settings (3.x line, pinned 3.10.1):
`search.default_search_timeout`: "the maximum amount of time that a search request can run before the request is canceled at the shard-level"; `search.cancel_after_time_interval`:
"After the specified time has been reached, the request is stopped and all associated tasks are canceled." (default -1 for both).

| Setting | Value | Kind | What happens |
|---|---|---|---|
| `search.default_search_timeout` | 30s | soft default; a request's own `timeout` takes precedence | the search is cut at the shard level, not at an exact instant; with `search.default_allow_partial_results` = true (the default, left as is; docs: "allows returning partial search results if a request times out or a shard fails") the answer is HTTP 200 with `timed_out: true` and PARTIAL hits (the 200 and `timed_out` flag are the engine's standard timeout response, not quoted from that page) |
| `search.cancel_after_time_interval` | 60s | hard backstop at the coordinating node; a request's URL parameter takes precedence | the request fails and its tasks are cancelled |
| `search.max_buckets` | 10000 | enforced | an aggregation past it fails |

Enforced versus session default: nothing here is a per-user limit. Any client may send its own `timeout` or `cancel_after_time_interval` (larger values included) and
the engine honours it over the default, so these settings protect against forgotten limits, not against a client that opts out. Consumers MUST check `timed_out` (and treat true as an error
unless a partial answer is acceptable). Module actors that must exceed the defaults: the restore drill (`gates/restore_drill.py`) passes its own 5m body `timeout` and
`cancel_after_time_interval=5m` and refuses a page with `timed_out` true (a partial page would corrupt the digest); the check pins this in code. Snapshot and restore requests are not searches and are
not bounded by these settings; the exporter and the health check call cluster and node statistics, not searches; the migrator's ledger `_search` and `_count` (default 30s HTTP client timeout)
fit inside both. No module script runs `_reindex`, but `bootstrap/classify.py` and `bootstrap/migrate.py` let a migration run it. Whether a reindex's internal scroll inherits these search limits was NOT verified; a migration that reindexes must carry its own per-request bounds and be tested. The drill's client socket timeout is 330 s so its 5m server-side bounds can take effect (the default 30 s client timeout would cut the call first).

## Going to a 3-node cluster
Remove `discovery.type: single-node`; set `cluster.initial_cluster_manager_nodes` (first start only) and `discovery.seed_hosts`. Run three
cluster-manager-eligible nodes so a quorum (2 of 3) survives one loss; add dedicated cluster-manager nodes (`node.roles: [cluster_manager]`, small heap)
once data nodes are busy so GC on a data node cannot stall elections. Set `cluster.routing.allocation.awareness.attributes: zone` with a `node.attr.zone`
per node (and forced awareness) so a primary and its replica never share a zone, and `number_of_replicas: 1` (drop `auto_expand_replicas`). The bootstrap
checks become hard failures: `vm.max_map_count >= 262144`, `bootstrap.memory_lock: true` (IPC_LOCK or no swap). Put every node DN in
`plugins.security.nodes_dn`, keep hostname verification on, use a snapshot repository on shared storage and a per-node `path.data` volume.

## Known limits
Nothing here is transactional (see `migrations/README.md`). The dev CA is throwaway (30 days). The health check and the exporter use a client certificate,
so the monitor role is reachable by anyone holding that key: keep it in the secret store. Query plans on 120 synthetic documents prove the SHAPE of a query, not its speed.
