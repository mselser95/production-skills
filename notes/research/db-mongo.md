# Research note: db-mongo (2026-12-04)

Shape: copy db-postgres (module.json unit_kind=database, language=mongodb, path `mongo`; placement `mongo/**` and `scripts/**` to root;
image.lock, compose.yml, conf/, bootstrap/, observability/, RUNBOOK.md, scripts/*-check.sh + scripts/tests/*-selftest.sh).
Budget note: researched with 24 tool calls; the WebFetch tool summarises pages with a small model, so figures below are "as fetched", not primary quotes.

## 1. Sources

| Source | Taken from it |
|---|---|
| https://www.mongodb.com/legal/support-policy/lifecycles | Server lifecycle table (Enterprise Advanced table; page has no separate Community table, Community builds from the same releases: UNVERIFIED for exact Community dates) |
| https://hub.docker.com/v2/repositories/library/mongo/tags?name=8. | Official image tags + index/amd64 digests (via summariser: re-resolve before pinning) |
| https://jepsen.io/analyses/mongodb-4.2.6 | Defaults lose data; what concerns avoid anomalies; transactions findings; retry bug SERVER-48307 |
| https://www.mongodb.com/docs/manual/reference/mongodb-defaults/ | Implicit default write concern, read concern `local`, journaling, arbiter exception, causal-consistency condition |
| https://www.mongodb.com/docs/manual/administration/security-checklist/ | The security checklist (section 3) |
| https://www.mongodb.com/docs/manual/tutorial/deploy-replica-set-with-keyfile-access-control/ | keyFile rules, rs.initiate, localhost exception, hostnames not IPs (5.0+) |
| https://www.mongodb.com/docs/manual/reference/connection-string-options/ | Client timeout/pool/retry defaults |
| https://www.mongodb.com/docs/manual/core/schema-validation/ | validator/validationLevel/validationAction. The detailed semantics I list are from the model's general knowledge: UNVERIFIED against the subpages |
| https://www.mongodb.com/docs/manual/core/backups/ | Backup method trade-off table, snapshot consistency rules |
| https://www.mongodb.com/docs/manual/reference/method/cursor.explain/ | Verbosity modes; gating fields (field notes UNVERIFIED vs "Explain Results") |
| https://www.mongodb.com/docs/manual/replication/ | Transactions need replica set + primary read pref; electionTimeoutMillis 10 s; arbiters hold no data |
| https://github.com/percona/mongodb_exporter (+ /releases) | Exporter flags, roles, image names, v0.55.0 notes |
| https://github.com/seppevs/migrate-mongo | Migration tool shape: up/down JS, `changelog` + `changelog_lock`, transactions via `client` |
| https://www.cisecurity.org/benchmark/mongodb | CIS benchmark versions (PDF content not readable; section list UNVERIFIED) |

## 2. Pinned versions

Lifecycle as fetched (release / EOL): 9.0 Sep 2026 / 2031-10-31; 8.3 May 2026 / 2029-10-31; 8.2 Sep 2025 / 2026-07-31 (already EOL today);
8.0 Oct 2024 / 2029-10-31; 7.0 Aug 2023 / 2027-08-31; 6.0 EOL 2025-07-31.
(The table shows 8.3 EOL equal to 8.0 EOL: oddly long for a minor-release line. UNVERIFIED, re-read the page when pinning.)

Decision: pin **MongoDB 8.0** (the long-support major, EOL 2029-10-31; same rule as db-postgres "major with a long window, not the newest").
Do NOT pin 9.0 (3 months old, no exporter/driver soak) and never 8.2 (EOL). Re-evaluate 9.0 once a 9.0.x patch exists and the exporter
lists it (exporter v0.54.0 notes mention 8.3/9.0 histograms behind `--collector.diagnosticdata-histograms`).

Image: official Docker Official Image `mongo` (Community). Compose reference `mongo:8.0.<patch>@sha256:<index digest>`, index digest (not per-platform), as in db-postgres.
The fetched tag list showed `8.0.38` with index digest `sha256:9441accde1ef1963cd2c03f8b375d0e68fd0eec1ee087fb5735a4a688023e4f4`
and `8.3.17`; those were summariser output and `8.0.38` looks stale for Dec 2026: **digest: to be pinned** by `docker buildx imagetools inspect` at build time.
Exporter: `percona/mongodb_exporter` (also `ghcr.io/percona/mongodb_exporter`), latest seen **v0.55.0** (2026-11-26); per-arch tags no longer published since 0.54.0, use the plain multi-arch tag; digest: to be pinned.
Alternative official exporter: none found from MongoDB for Community (UNVERIFIED; Atlas has its own metrics API, Ops Manager has an agent). Decision: percona.
Staleness policy: same as db-postgres (180 d WARN, 365 d FAIL on `verified_utc`).

## 3. Secure defaults

MongoDB security checklist mapped to gates (source: checklist page):
- Access control on + SCRAM (default; Community also X.509). Internal auth via keyFile (dev/small) or X.509 (prod; docs say keyFile is for test/dev).
- RBAC: user admin first, one unique user per app, least privilege.
- TLS on every connection (`net.tls.mode: requireTLS`), client and member traffic. Generate dev CA via `tls-init.sh` like db-postgres.
- Encryption at rest: WiredTiger encryption is Enterprise-only; for Community use host/volume encryption (dm-crypt). NOT provable locally.
- Network: `net.bindIp` to the compose network only, no published port in the default compose (or 127.0.0.1 only); `--noscripting` (`security.javascriptEnabled: false`) unless `$where/$function/mapReduce` used.
- Run as the image's `mongodb` user, `cap_drop: ALL`, `read_only` rootfs + tmpfs, `no-new-privileges`.
- Logs to stdout (container) for central store; auditing is Enterprise-only (state as "not available on Community").
- Secrets as files: `MONGO_INITDB_ROOT_PASSWORD_FILE`, keyFile mounted from a secret (mode 0400, owned by uid of mongod; base64, 6-1024 chars; `openssl rand -base64 756`). Never env passwords.
- Hostnames, not IPs, in the replica config (5.0+ startup validation fails on IP-only).
- Supply chain: digest pin; exporter digest pin; migrations tool pinned in lockfile with min release age; monitor CVEs and EOL (checklist "ongoing" items).

Roles (created by `bootstrap/10-roles.js`, run by the image's `/docker-entrypoint-initdb.d`, only on first init):
- root: `root` on admin, break-glass, password file, never used by app.
- app: `readWrite` on the app db only (custom role `appRW` with `find,insert,update,remove` and NO `createIndex/dropCollection/collMod`, so the app cannot drop validators).
- readonly: `read` on app db.
- migrator: custom role with `createCollection, createIndex, dropIndex, collMod` + data actions on the app db (collMod is how validators change). No `dropDatabase`.
- monitor: `clusterMonitor` on admin + `read` on `local` (exporter requirement, from the exporter README); PBM collector would add `find` on admin: not used.
- Gate: bootstrap test connects as each role and asserts allowed AND denied actions (e.g. app `collMod` -> Unauthorized; monitor `find` on app db -> Unauthorized). Mutation: grant `dbOwner` to app -> test RED.

## 4. Operability

Topologies:
- **Dev / hermetic CI: single-node replica set** (`--replSet rs0 --keyFile`, `rs.initiate()` with ONE member whose host is the compose service DNS name). Needed because transactions and change streams only work on replica sets. Docs page does not describe the single-node recipe: the recipe is general knowledge, so prove it in the container test (UNVERIFIED until run).
  Healthcheck: `mongosh --quiet --eval 'db.hello().isWritablePrimary' ` must print true; do not use `ping` (passes before the set is initiated). With auth, authenticate with the monitor user via password file.
  Gotcha: with keyFile, `rs.initiate` must go through the localhost exception, once, before the first user exists; the init script does it in a retry loop. Init scripts in `docker-entrypoint-initdb.d` run against a temporary mongod WITHOUT replset/auth in the official image, so replset init is a separate sidecar/command (`mongo-init` one-shot) in compose. UNVERIFIED mechanics, prove in the bootstrap test.
- **Prod: 3-member replica set** (1 primary + 2 secondaries, data-bearing, 3 failure domains). Not an arbiter: with 2 data nodes + 1 arbiter the implicit write concern drops to `w:1` (defaults page), which is exactly what Jepsen shows loses acknowledged writes. Ship the prod overlay as compose.prod.yml rendering three members for a smoke test; real multi-host is NOT provable locally. Failover about 12 s median (electionTimeoutMillis 10 s).
- Prod internal auth: X.509 recommended by the docs over keyFile; ship keyFile for dev, X.509 as documented prod path (module generates certs in dev only).

Durability knobs: journaling on (default), `writeConcernMajorityJournalDefault: true` (rs config, default), `storage.wiredTiger.engineConfig.cacheSizeGB` set explicitly in containers (container memory limit is not always respected: UNVERIFIED), oplog size `replication.oplogSizeMB` explicit, `slowOpThresholdMs`, profiler level 1 for slow ops.

Metrics (percona exporter; names to verify in the scrape test, as db-postgres did with required-metrics.txt). Exporter names confirmed only: `mongodb_up`, `mongodb_ss_wt_log_log_bytes_written`, `mongodb_shards_collection_chunks_count`, labels `cl_role cl_id rs_nm rs_state`. All others below are UNVERIFIED names from general knowledge: settle on the first container scrape.
| Metric | Alert | Threshold (source) |
|---|---|---|
| `mongodb_up` | MongoDown | == 0 for 1m (convention); `absent()` -> ExporterAbsent |
| `mongodb_rs_members_state` / `mongodb_mongod_replset_my_state` | NoPrimary / MemberNotHealthy | no member in state 1 for 1m; state not in {1,2} (rs state codes: docs) |
| `mongodb_mongod_replset_member_replication_lag` | ReplicationLag | > 10 s for 5m (convention, tune to oplog window) |
| `mongodb_mongod_replset_oplog_head_timestamp - tail` (oplog window) | OplogWindowShort | < 24h (convention) |
| `mongodb_ss_connections{conn_type="current"}` vs `available` | ConnectionsHigh | current/(current+available) > 0.8 (convention) |
| `mongodb_ss_wt_cache_bytes_currently_in_the_cache` vs max | CacheFull | > 95% (WiredTiger guidance; convention) |
| `mongodb_ss_opcounters` rate, `mongodb_ss_asserts` | Asserts | rate > 0 sustained: dashboard-only first |
| `mongodb_ss_wt_concurrentTransactions` / tickets available | TicketsExhausted | available == 0 (8.0 changed ticket model: UNVERIFIED) |
| `mongodb_dbstats_*` (dataSize, storageSize) | DiskGrowth | predict_linear fill < 24h with node_exporter disk (convention) |
| `mongodb_ss_wt_log_log_bytes_written` | dashboard-only | journal write volume |
Promtool: `promtool check rules` + `promtool test rules` with synthetic series per alert (same structure as postgres.rules.test.yml); selftest mutates a threshold or `for:` and expects RED; parity-check ensures every alert metric is in required-metrics.txt and every orphan is marked dashboard-only.
Exporter flags: `--mongodb.uri` (credentials via `MONGODB_USER`/`MONGODB_PASSWORD`, secret file read by entrypoint, not argv), `--collect-all` is NOT in README (UNVERIFIED): use explicit `--collector.diagnosticdata --collector.replicasetstatus --collector.dbstats`; `--compatible-mode` OFF for a new module (new names only).

Backup/restore:
- `mongodump` (+ `--archive --gzip --oplog`) logical, consistent-to-end-of-dump with `--oplog` on a replica set; docs call it for "small deployments", high RTO, no PITR, no sharded consistency. mongorestore with `--oplogReplay`. Flag semantics from general knowledge: UNVERIFIED, prove in container.
- Filesystem/volume snapshot: low RTO, needs journal on the same volume, `db.fsyncLock()` to reduce inconsistency; no PITR; not provable locally.
- PITR needs Ops/Cloud Manager (Enterprise) or Percona PBM (UNVERIFIED for Community 8.0).
Decision: module ships a `backup-restore` round-trip gate with mongodump `--oplog --archive --gzip` to a restore into a scratch container, comparing doc counts and validator presence; documents snapshots+PBM as prod choice in RUNBOOK. Never pass credentials on argv (use a config file / `--uri` from env file).

## 5. Client best practices

Defaults (connection-string page): serverSelectionTimeoutMS 30 s, connectTimeoutMS 10 s, socketTimeoutMS none, maxPoolSize 100, minPoolSize 0, retryWrites/retryReads true in official drivers, `timeoutMS` (CSOT) none by default, `wtimeoutMS` deprecated in favour of `timeoutMS`.
Rules for every language: one long-lived client per process; `replicaSet=` + all hosts (or SRV) in the URI; TLS on; `w=majority`; `readConcernLevel=majority` for state-bearing reads; `timeoutMS` per operation (covers server selection, checkout, execution) instead of ad-hoc socket timeouts; `serverSelectionTimeoutMS` 5 s (fail fast, tune); `maxPoolSize` sized to concurrency not 100 blindly; app-level backoff only on top of driver retry for errors the driver does not retry; idempotent writes via `_id`/unique index and `updateOne ... upsert` since a retried commit may report failure after committing (Jepsen: "some error codes reported failure even though the transaction had committed").
Transactions: set readConcern `snapshot` and writeConcern `majority` EXPLICITLY on the transaction (collection/db settings are ignored inside it; Jepsen); use `withTransaction` helper (retries TransientTransactionError / UnknownTransactionCommitResult); keep them short; read preference primary; do not claim serializability.
Causal consistency: only valid with majority read AND majority write (defaults page, Jepsen 3.6.4/4.2.6).
Libraries (all official, from mongodb.com driver pages; versions to pin at build, UNVERIFIED here): Go `go.mongodb.org/mongo-driver/v2` (verify v2 is current); Rust `mongodb` crate; Python `pymongo` (sync) / `pymongo` async API (AsyncMongoClient) rather than Motor (Motor deprecated in favour of PyMongo async: UNVERIFIED); Node `mongodb` (driver) , TypeScript types built in. Gate in generated services: a lint/grep that forbids a connection string without `w=majority` and `timeoutMS`, and an integration test hitting the single-node set.

## 6. Lint / format / static analysis

No first-party mongosh linter exists (none found). Stack:
- `shellcheck` on init/entrypoint shell (same as db-postgres).
- mongosh/`.js` scripts: run with `mongosh --nodb --file` is not a syntax check; use ESLint (flat config, `globals: db, rs, sh, use, print, printjson, ObjectId, ISODate, NumberLong, Decimal128`) + `no-undef`, `eqeqeq`, plus Prettier (`--check`). Run in a pinned `node` container via `npx --no-install` with lockfile; versions: to be pinned (UNVERIFIED). Cheaper hermetic alternative: `node --check` for syntax only.
- `$jsonSchema` validator checks (custom, in `scripts/mongo-validator-check.sh`): (a) every collection declared in `schemas/*.json` has `bsonType:"object"`, `required`, `additionalProperties:false` (project policy), no unknown keyword (Mongo supports a subset of JSON Schema; unsupported keywords like `$ref`, `$schema`, `default`, `format` are rejected: general knowledge, UNVERIFIED); (b) apply to a real mongod with `createCollection`/`collMod` and run accept/reject fixtures (valid doc inserts, each mutated doc is rejected with code 121 DocumentValidationFailure); (c) `validationLevel: strict`, `validationAction: error` asserted via `listCollections`.
- Explain-plan gate (`scripts/mongo-explain-check.sh`): for each query in `queries/*.json`, run `explain("executionStats")` on a seeded fixture; fail on `COLLSCAN` anywhere in the winningPlan tree, `totalDocsExamined/nReturned > N` (default 10), `SORT` stage without index (in-memory sort). Walk `inputStage/inputStages` (and `shards` when sharded). Do not gate on `executionTimeMillis` (noisy). Mutation: drop the index -> COLLSCAN -> RED.
- Index policy gate: every unique/compound index declared in `indexes/*.json`; compare with `listIndexes` (no drift); flag unused via `$indexStats` as warning only.
- mongod config validation: `mongod --config mongod.conf` has no dry-run flag found (UNVERIFIED); validate via container start + `db.adminCommand({getCmdLineOpts:1})` asserting `requireTLS`, `authorization: enabled`, `bindIp`, `javascriptEnabled:false`.
- Compose/config checks: `docker compose config`, hadolint not needed (no Dockerfile unless exporter wrapper), gitleaks, `db-pin-check.sh` clone.
Migrations tool choice: **migrate-mongo** (JS up/down, `changelog` + lock collection `changelog_lock` with TTL, transaction support through `client` since 7.0.0, ESM since 9.0.0, Node 20+; MIT, 334 commits; activity/last release UNVERIFIED). Alternatives not evaluated deeply (mongosh scripts with an own version collection; Mongock is JVM). Policy: migrator role only; each migration idempotent; validator changes via `collMod` in the migration; roll-forward preferred, `down` only for dev. For existing data: audit with `$nor:[{$jsonSchema}]`, then `warn`/`moderate`, then `error`/`strict`.

## 7. Testing strategy

| Tier | What | Hermetic in CI? |
|---|---|---|
| Unit | pure JS (validators JSON shape, config renderers) | yes |
| Static | shellcheck, eslint, prettier, promtool check rules | yes |
| Rule tests | promtool test rules with synthetic series | yes |
| Container integration | single-node RS boot, healthcheck, bootstrap roles allowed/denied, validator accept/reject, explain gate, migration up/down, dump/restore round-trip, exporter scrape contains required-metrics | yes (docker, under 2 min budget: UNVERIFIED, mongod boot ~10 s) |
| Failure injection | kill container -> restart -> data intact and set re-elects; stop writes with `fsyncLock`; wrong password/no TLS rejected; connection with `w:1` default flagged | yes (single node); real failover needs the 3-member overlay (3 containers, heavier: optional job) |
| Contract | service driver config vs module (URI includes `w=majority`, `timeoutMS`) | yes |
Jepsen-style partition testing: NOT provable locally in CI.

## 8. Papers and standards

- Jepsen MongoDB 4.2.6 (2020-05-15): defaults (`w:1`, read `local`) lose acknowledged writes on failover; only `linearizable`+`majority` single-doc looked safe; transactions at `snapshot`+`majority` still showed G2/G-single/G1c anomalies, attributed to retry bug SERVER-48307 (patch scheduled for 4.2.8, fix not verified on the page). No later Jepsen MongoDB report found (search 2025-2026: none). Implies: explicit majority concerns everywhere, explicit transaction concerns, call transactions "snapshot isolated", do not trust retried-commit error codes, materialize conflicts for serializability.
- Jepsen 3.6.4 (referenced by the 4.2.6 page): causal consistency holds only with majority read and write.
- CIS MongoDB Benchmark: latest listed v2.0.0 for MongoDB 7 and 8 (also v1.1.0 for 6, 1.2.0 for 5). Section list not readable (PDF/membership): UNVERIFIED. Implies mapping our gates to its themes (auth, TLS, least privilege, logging, file permissions, no scripting); cite benchmark ids only after downloading it.
- MongoDB Security Checklist (section 3).
- MongoDB WiredTiger/replication docs: majority commit point, oplog.
- OWASP: NoSQL injection (operator injection via `$ne`/`$where` in request bodies) implies services must validate input types before building filters (client section; UNVERIFIED citation URL, not fetched).

## 9. Proposed module layout (file -> gate -> mutation)

```
prod-new/modules/db-mongo/module.json                    -> module registration test      -> drop unit_kind: RED
mongo/image.lock                                          -> mongo-pin-check.sh            -> `latest` tag or missing digest: RED
mongo/compose.yml (single-node RS, healthcheck, secrets) -> pin-check + `compose config` + container test -> remove healthcheck / publish 0.0.0.0:27017: RED
mongo/compose.prod.yml (3 members, X.509 path)           -> config render test            -> use arbiter (2+1): RED
mongo/conf/mongod.conf (auth, requireTLS, bindIp, noscripting) -> getCmdLineOpts assertion -> authorization: disabled: RED
mongo/bootstrap/10-roles.js, 20-replset-init.sh           -> mongo-bootstrap-test.sh (allowed+denied per role) -> grant dbOwner to app: RED
mongo/bootstrap/tls-init.sh, keyfile gen                  -> keyfile mode/length check; TLS-only connect test -> chmod 644: mongod refuses start: RED
mongo/schemas/*.json ($jsonSchema)                        -> mongo-validator-check.sh      -> remove `required` or additionalProperties:false: reject-fixture passes: RED
mongo/indexes/*.json, mongo/queries/*.json                -> mongo-explain-check.sh        -> delete an index: COLLSCAN: RED
mongo/migrations/ (migrate-mongo, package-lock.json)      -> migration up/down/up test; lockfile + min-release-age check -> non-idempotent migration: second up RED
mongo/observability/exporter/*, image.lock                -> db-scrape-test (required-metrics.txt) -> rename a required metric: RED
mongo/observability/alerts/mongo.rules.yml + .test.yml    -> promtool check+test, parity-check -> change threshold/for: test RED; alert w/o required metric: parity RED
mongo/observability/RUNBOOK.md                            -> parity check each alert has a runbook anchor -> remove anchor: RED
mongo/secrets/*.example, .gitignore, .env.example         -> gitleaks + "no secret in env" grep -> inline password in compose: RED
scripts/mongo-ci-wired.sh                                 -> checks every script is invoked in CI -> remove a call: RED
scripts/mongo-backup-restore-test.sh                      -> round-trip doc count + validators -> corrupt archive: RED
scripts/tests/*-selftest.sh                               -> each gate has a mutation selftest (as db-postgres)
```

## 10. NOT provable locally

- Real 3-host failover, partitions, Jepsen-style correctness, network-latency effects (only 3 containers on one host).
- X.509 with a real PKI, certificate rotation; encryption at rest (Enterprise or volume-level cloud KMS); auditing (Enterprise only).
- Volume snapshots, PITR (Ops Manager/PBM), cross-region restore, restore time on production data size.
- CIS benchmark scoring (needs the PDF or CIS-CAT Pro) and the STIG.
- Exact exporter metric names, image digests, driver versions: re-resolve in the first container run.
