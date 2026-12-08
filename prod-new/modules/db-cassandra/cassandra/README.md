# cassandra - Apache Cassandra 5.0, one node, secure by default

Engine: Apache Cassandra 5.0.8 (**Apache-2.0**, a wide-column store), the official image pinned by digest in `image.lock`. One node for
development and CI; `README` section "Going to 3+ nodes" says what changes. No account, no network service beyond Docker needed.

## What is shipped
| Path | Purpose |
|---|---|
| `compose.yml` | database (uid 999, read-only root, caps dropped, 1.5 GiB limit, 512 MiB heap) and a `tools` service sharing its network namespace |
| `conf/cassandra.yaml` | the overrides; `conf/settings.table` is the ONE table of expected values (hermetic check AND live read-back from `system_views.settings`) |
| `conf/grants.table`, `conf/denials.table` | roles and privileges (parsed against invariants, set equality with `10-roles.cql`) and statements that must be refused |
| `bootstrap/` | `tls-init.sh`, `init.sh`, `migrate.sh`, `cqlclass.py` (the ONE CQL classifier), `backup.sh`, `probe.sh`, `trace-queries.sh` |
| `migrations/`, `schemas/`, `queries/`, `gates/` | forward-only `.cql`, index declarations, the hot queries, the static query gate |
| `observability/` | JMX exporter, `required-metrics.txt`, alert rules with a rules test, `RUNBOOK.md` |

## Bring-up
```
bash cassandra/bootstrap/tls-init.sh                     # throwaway CA + keystore + random passwords into secrets/ (0400, git-ignored)
bash cassandra/bootstrap/dc.sh --obs up -d --wait cassandra exporter
bash cassandra/bootstrap/dc.sh --obs run --rm tools /bootstrap/init.sh      # superuser from its secret file, roles, keyspaces; DROPs cassandra/cassandra
bash cassandra/bootstrap/dc.sh --obs run --rm tools /bootstrap/migrate.sh   # forward-only migrations, as app_migrator
```
`dc.sh` is the only compose entry point: explicit `-f` files, no implicit `.env`, no `COMPOSE_*` from the caller. The native port is published on
127.0.0.1 only; JMX (authenticated, `monitor` read-only, `backup` and `admin` read-write) is never published.

## Security model
- Native protocol: TLS required (`client_encryption_options.enabled: true, optional: false`); plaintext clients are refused. The CA is generated at
  bring-up by `tls-init.sh` (keytool in the pinned image) and lives only in `secrets/`; the keystore password is rendered into a tmpfs copy of the yaml.
- `PasswordAuthenticator` + `CassandraAuthorizer` + `CassandraNetworkAuthorizer` (roles limited to `datacenter1`). `init.sh` creates the `admin`
  superuser from a secret file, then **drops the default `cassandra` role** (the live run proves the default login is refused).
- Roles (`conf/grants.table`): `app_migrator` (CREATE and SELECT on `app`, ALTER per table; SELECT + MODIFY on the two ledger tables), `app_rw`, `app_ro`, `monitor`,
  `backup`. Cassandra grants a creator ALL permissions on a table it creates (DROP, AUTHORIZE...): the runner REVOKEs them right after each `CREATE TABLE`.
- Guardrails (`conf/cassandra.yaml`): `allow_filtering_enabled`, `materialized_views_enabled`, `sasi_indexes_enabled`, `user_defined_functions_enabled`,
  `transient_replication_enabled`, `drop_compact_storage_enabled`, `simplestrategy_enabled`, `drop_truncate_table_enabled`, `drop_keyspace_enabled` all `false`;
  tombstone warn 1000 / fail 10000; partition size warn 50 MiB / fail 100 MiB; IN and batch limits. **Guardrails do not bind superusers**: the destructive lane
  runs as `admin`, and every other role is bound (the live run proves TRUNCATE by `app_rw` is refused). Thrift does not exist in 5.0.

## Data model (query first)
One table per query; the partition key is chosen so each partition stays bounded, the clustering order serves the sort the query needs.
`readings_by_device_day` ((device_id, day), ts DESC) TWCS 1 day + TTL 30 days: append-only, expires together, so sstables drop whole and TTL
creates no tombstone storm. `orders_by_customer_month` ((customer_id, month), created_at DESC, order_id): a month bucket bounds the partition;
a plain index on the 4-valued `status`, used only with the full partition key (`schemas/indexes.json` declares its cardinality). `customers_by_id`: a point lookup.
`gates/query_check.py` reads `queries/*.cql` against the schema the migrations build and refuses: a partition key not fully bound, ALLOW FILTERING,
an unbounded `IN`, a missing or large LIMIT, an unindexed or high-cardinality-index condition, a consistency other than LOCAL_QUORUM / QUORUM; seven
negative fixtures in `gates/negative/` must be refused. The live run TRACEs every query and requires a single-partition read at the declared consistency.

## Migrations
Forward-only `NNNN_name.cql` run by `migrate.sh` under ONE lock (a lightweight-transaction row with a TTL, renewed per statement) with a ledger
(`app_ledger.schema_migrations`: version, checksum, state). **DDL is not transactional**: a file that fails halfway keeps its earlier statements and
its ledger row stays `started`; later runs refuse it until an operator repairs it. **Concurrent schema changes cause schema disagreement**, so the runner
waits for agreement (`system.local` vs `system.peers_v2`) after every statement. The classifier (`bootstrap/cqlclass.py`, the same file the check imports)
allows `CREATE TABLE`, `CREATE INDEX` (plain), `ALTER TABLE ... ADD`, and `WITH` options only from an allowlist (clustering order, compaction class,
`default_time_to_live`, `gc_grace_seconds`, comment); everything else is refused. The destructive lane
(`migrate.sh --destructive FILE|- --table app.T --expect-count N`) takes TRUNCATE, DROP TABLE, ALTER ... DROP, ALTER ... WITH on exactly the named
table, and only when `SELECT count(*)` equals the operator's count. `DROP/ALTER KEYSPACE` is never run by the runner.

## Migration lint
`make lint-migrations` (run by `make verify`, and by `scripts/cassandra-check.sh` as rule `MIGRATION-LINT`, held at zero findings and zero suppressions on the shipped
files) runs `gates/migration_lint.py --migrations migrations --indexes schemas/indexes.json`; paths are relative to the unit, the same in this tree and in an assembled
repo. It tokenizes CQL (strings with doubled quotes, `$$` literals, quoted identifiers, `--`, `//` and `/* */` comments), so a keyword or `;` inside a literal or comment
is never a rule hit. Closed world: an unrecognised statement or ALTER form is a finding. Exit 0 clean, 1 findings, 2 lint error (unreadable or undecodable file,
unterminated literal or comment, bad index list, zero files). It sits BESIDE `bootstrap/cqlclass.py`, which stays the authority on what the runner executes: the lint loads that
file and puts every statement through its parser for the file's lane (`migrations/*.cql` normal, `migrations/destructive/*.cql` destructive), so a statement kind or name the runner
refuses (a UDT, an unqualified or foreign-keyspace table, a quoted identifier, `ADD IF NOT EXISTS`) is never lint-clean: finding `RUNNER-REFUSES`. The selftest checks that
equivalence on every fixture.

| Rule | Why (source) |
|---|---|
| `DESTRUCTIVE-OUTSIDE-LANE` | DROP TABLE/KEYSPACE/INDEX/MATERIALIZED VIEW/TYPE, TRUNCATE, ALTER ... DROP, ALTER ... WITH belong in `migrations/destructive/` (this README, Migrations) |
| `ALTER-COLUMN-TYPE`, `RENAME-NON-KEY-COLUMN` | CQL 5.0 DDL, ALTER TABLE: the forms are ADD, DROP, RENAME, ALTER ... MASKED, WITH; "Non primary key columns cannot be renamed." A table not created by an earlier migration cannot be shown to have that column in its key, so it is a finding |
| `INDEX-NOT-DECLARED`, `CUSTOM-INDEX`, `MATERIALIZED-VIEW` | `schemas/indexes.json` is the one allow-list (a 2i is local; "only recommended when used in conjunction with a partition key", CQL 5.0 Indexing concepts); custom indexes and views are off by guardrail; the docs list view limits (MV Limitations) |
| `NOT-IDEMPOTENT` | CREATE and DROP (TABLE, INDEX, KEYSPACE, TYPE, MATERIALIZED VIEW) need IF [NOT] EXISTS (CQL 5.0 DDL). `migrate.sh` never re-runs a failed file (it stays `started`; an operator repairs by hand, possibly by replaying it), so the guard serves that manual replay, single-statement file or not. DECISION: ALTER ... ADD/DROP/RENAME are NOT held to a guard: the 5.0 grammar has `ADD IF NOT EXISTS`, but the runner's classifier refuses it, and the applied `0005` has none (an applied file is never edited, its checksum is in the ledger); after a half-applied ALTER the operator reads the schema instead |
| `DATA-IN-MIGRATION`, `ALLOW-FILTERING`, `USING-TIMESTAMP` | INSERT/UPDATE/DELETE/SELECT/BATCH are not transactional with the DDL (CQL 5.0 DML, BATCH); ALLOW FILTERING "explicitly executes a full scan"; USING TIMESTAMP changes write ordering |
| `KEYSPACE-SIMPLESTRATEGY`, `KEYSPACE-RF-BELOW-PRODUCTION`, `KEYSPACE-DURABLE-WRITES-OFF` | SimpleStrategy "is generally not a wise choice for production"; RF 3 per datacenter is the stance of "Going to 3+ nodes"; durable_writes false is "at your own risk" (CQL 5.0 DDL, CREATE KEYSPACE) |
| `GC-GRACE-LOW`, `COMPACTION-REPLACED` | gc_grace_seconds below 3600, or not a plain unsigned integer (negative, fractional, a word: never read as "not low"; the replication factors of `KEYSPACE-RF-BELOW-PRODUCTION` follow the same rule, per datacenter, as a number or a string) (the check's own floor) outruns repair; ALTER ... WITH compaction "will erase ALL previous compaction options" (CQL 5.0 DDL, ALTER TABLE) |
| `RUNNER-REFUSES`, `UNRECOGNISED-STATEMENT`, `UNRECOGNISED-ALTER`, `UNTERMINATED-STATEMENT`, `EMPTY-MIGRATION` | the closed world (the runner's own verdict, then this lint's kinds); not suppressible. A replication map or option it cannot read is refused, never passed |
| `UNUSED-SUPPRESSION`, `UNKNOWN-SUPPRESSION`, `BAD-SUPPRESSION` | a suppression is `-- cassandra-lint-allow RULE: reason` (line comment) on or directly above ONE statement; it silences that rule on that statement, is counted in the summary line `cassandra-migration-lint: N file(s), M finding(s), K suppression(s)`, and an unused, unknown, reasonless or closed-world suppression is itself a finding |

`migrations/destructive/` protocol (one for the tree check, this README and the lint): reviewed `name.cql` files may live there for version control; the tree check allows them, the check classifies them with the runner's destructive allowlist, the lint treats them as the destructive lane (DROP/TRUNCATE/ALTER ... DROP/WITH allowed there and only there, every other rule applies), and the normal run never reads the directory.

The selftest proves each rule with a bad and the nearest good fixture (3599/3600, RF 2/3, declared/undeclared index) and with DETECTOR-LEVEL mutants: a copy of the lint gets the real condition changed (floor moved, `<` to `<=`, match inverted, lane test flipped, suppression scope widened ...), the mutation must apply, and a fixture must go red.

**What this lint does not catch.** The server's own refusals and the real schema (a column that does not exist, a type mismatch, an index on a partition key); whether a
`default_time_to_live` change touches rows already written (not stated in the 5.0 pages read, so not a rule); a range DELETE's tombstones (DML is refused whole);
re-adding a dropped column (5.0 DDL says a same-name column "can be re-added, unless the dropped column was a non-frozen column like a collection"; the corruption-on-different-type
claim is not in the page, so there is no rule); one schema change per file (the runner already waits for schema agreement after EVERY statement, so a per-file rule has no basis);
whether the table in a rename is a primary-key column when the table was created outside `migrations/`; anything in `bootstrap/*.cql`, roles and grants (`cqlclass.py` and the
check judge those); the content of a custom index class.

## Backup and restore drill
`bootstrap/backup.sh backup ID` takes `nodetool snapshot` (JMX user `backup`), the schema (`DESCRIBE KEYSPACE`) and per-table rows + sha256 over the sorted
rows into `/backups/ID`; `restore ID KEYSPACE` loads it into a FRESH keyspace on the node (`nodetool refresh`) and compares rows and checksum. The
checksum proves visible rows, not sstable bytes. Copy `/backups` off the host; `backup_last_success.prom` feeds the freshness alert.

## Going to 3+ nodes
- **Replication factor** 3 per datacenter for `app`, `app_ledger` and `system_auth`, `system_traces`, `system_distributed` (they are 1 here), with
  `NetworkTopologyStrategy` (never SimpleStrategy) and the datacenter names your snitch reports; `ALTER KEYSPACE` then `nodetool repair`.
- Snitch `GossipingPropertyFileSnitch` with `cassandra-rackdc.properties`; **seeds**: 2-3 stable addresses per datacenter, never every node, never itself alone.
- **Consistency levels**: LOCAL_QUORUM reads and writes (R + W > RF), the gate allows only LOCAL_QUORUM and QUORUM; ONE/ANY give up read-your-writes.
- **Repair**: `nodetool repair -pr` on every node within `gc_grace_seconds` (10 days), or schedule incremental repair; lowering `gc_grace_seconds` needs a faster cycle.
- Internode encryption `all` (`server_encryption_options`), the exporter and JMX per node, JMX still authenticated and unpublished, `auth_*` caches tuned.
- `app_migrator` holds ALTER per TABLE only: the runner grants it after each CREATE TABLE and revokes the creator's DROP/MODIFY/SELECT/AUTHORIZE (`cqlclass.py split`, the `.post` file).
  It has NO keyspace-level ALTER, so `ALTER KEYSPACE app WITH replication` outside the runner is refused by the server (live probe `alter-probe.sh`); the replication read-back
  (`readback.sh replication` vs the value pinned in `10-roles.cql`) stays as the detective control. What a per-table ALTER still allows around the runner: ALTER TABLE ... DROP/ADD
  columns and CREATE/DROP INDEX on a table it created; Cassandra has no finer split. The migrator also holds MODIFY on the two ledger tables: INSERT cannot be split from UPDATE/DELETE
  in Cassandra permissions (they are per table), so a person with the migrator login could rewrite the ledger; only the runner's classifier guards that. Keep the login out of application hands.
- Infrastructure is pinned BY CONTENT (the PIN rule: compose, engine yaml, bootstrap, gates, alert rules and their tests, the live/selftest scripts) and the file set is closed. After an intended
  change run `bash scripts/cassandra-check.sh --repin` (prints what moved, rewrites the pin block) and review the diff. Users edit only migrations (every table needs a bounded
  `default_time_to_live` of 1 day..2 years or a `-- ttl-reviewed: <reason>` line), `conf/grants.table`, queries and schemas.

## Changing the unit
PIN what a user of the unit never touches; PARSE (typed, bounded) what they ordinarily change. An ordinary change needs no repin and no edit of the check.

| Ordinary change | Files to touch | Command |
|---|---|---|
| a new table or column | `migrations/NNNN_*.cql` (a table states its compaction class AND a comment option, the check requires both; a table with clustering columns also `CLUSTERING ORDER BY`; it needs `default_time_to_live` of 1 day..2 years, or `-- ttl-reviewed: <table> <reason>` on the line directly above its CREATE TABLE) | `bash scripts/cassandra-check.sh`; the migrator's per-table ALTER grant is derived from the migrations (check and runner), nothing else to edit |
| a new application role | `bootstrap/10-roles.cql` (CREATE ROLE + GRANTs), `conf/grants.table` row(s), `secrets/roles/cassandra_<name>_password.example` | `bash scripts/cassandra-check.sh`; invariants: only admin holds AUTHORIZE or keyspace ALTER/DROP/CREATE; application roles hold SELECT/MODIFY on keyspace `app` or named app tables; nothing on `system*`/ALL KEYSPACES/ALL ROLES; one superuser (admin) |
| JVM heap | env `CASSANDRA_HEAP` (default 512M; check bounds 256M..640M, at most half of the 1536m limit) | `CASSANDRA_HEAP=384M docker compose ...` via `bootstrap/dc.sh` |
| host port, backup dir, secrets dir | env `CASSANDRA_PORT`, `CASSANDRA_BACKUP_DIR`, `CASSANDRA_SECRETS_DIR` | none |
| queries and indexes | `queries/*.cql`, `schemas/indexes.json` | `bash scripts/cassandra-check.sh` |
| anything pinned (compose, engine yaml, bootstrap, gates, alert rules and their tests, `conf/settings.table`, `conf/denials.table`, live and neuter scripts) | the file | `bash scripts/cassandra-check.sh --repin` prints every moved hash and rewrites the block; review that diff. The pin exists because these files ARE the guarantees (auth, TLS, entrypoint, alert thresholds): a repin is a deliberate act, and the selftest holds a WITNESS of the pin block, so a repin shows up in two places |

A minimal valid migration for a new table (the selftest drops exactly this block in as the next version and requires it green, so it cannot rot):

<!-- example-migration:begin -->
```cql
-- ttl-reviewed: widgets_by_id kept until the owner deletes them (a reference table, no retention window)
CREATE TABLE IF NOT EXISTS app.widgets_by_id (
  widget_id uuid PRIMARY KEY,
  label text
) WITH compaction = {'class': 'SizeTieredCompactionStrategy'}
  AND comment = 'widget by id; updated in place, so size-tiered fits';
```
<!-- example-migration:end -->

Security-critical engine values (authenticator, authorizer, role manager, TLS enabled/not optional, accepted protocols, AEAD cipher suites, `auto_snapshot`) are also RULES in the check, independent of the pins: repinning a weakened file stays red.

## Known limits (stated, not hidden)
Single node: no replication, no repair, no real consistency trade-off is exercised. The exporter image is `bitnamilegacy/jmx-exporter:1.3.0` (Prometheus JMX exporter 1.3.0, Apache 2 licensed; a legacy third-party packaging (frozen since 2025-06, no
official versioned image exists; REVISIT when a CVE lands in that image or upstream ships an image: then fetch the upstream agent jar by sha256 into a small pinned base image); bump procedure in `observability/image.lock`); JMX has no numeric schema-version metric, so schema disagreement has a runbook section but no alert. Backup freshness is a textfile
metric the operator's collector must scrape. TRACE proves the plan for the seeded data; a production partition distribution can differ. The `ALTER` privilege caveat above.
Measured in `scripts/cassandra-live.sh` on Docker Desktop (arm64); the README of the repo records versions.

The live lane (`scripts/cassandra-live.sh`) takes about 8-10 minutes wall under load (5.5 minutes quiet); each live mutant is one full run.
