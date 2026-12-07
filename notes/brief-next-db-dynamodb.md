# Brief: `db-dynamodb` module (DynamoDB-API key-value/document store), production-skills
Recon 2026-12-07 on origin/master (db-cassandra, db-sqlserver READMEs, scripts), origin/goal/state notes/brief-module-db.md. Read-only; nothing built or run.

## 1. Licence findings (FIRST DELIVERABLE) and recommendation
House rule (brief-module-db.md): the engine must be an OPEN-SOURCE licence, stated in README; images pinned by digest. Verdicts (all 2026-12-07, primary sources):
| Candidate | Licence verdict | Acceptance step? | Hermetic+container lane without owner? |
|---|---|---|---|
| **ExtendDB** `extenddb/extenddb-dev` (AWS-maintained adapter, serves DynamoDB API over SQLite/Postgres) | Apache-2.0 (github.com/ExtendDB/extenddb README). "Not DynamoDB, contains no DynamoDB source code." | None found | YES. Docs say dev image is for local dev + CI only (plain HTTP, SigV4 verified, seeded credential has full access): bind 127.0.0.1 only. |
| **DynamoDB Local** (`amazon/dynamodb-local` image, jar, Maven `software.amazon.dynamodb:DynamoDBLocal` 3.3.2) | NOT VERIFIED. AWS docs say "download for free", dev/test only; neither the AWS docs pages nor the Docker Hub page carry a licence text. Telemetry ON by default (`-disableTelemetry`, `DDB_LOCAL_TELEMETRY=0`). Docker Hub shows only a moving `latest` tag. | None found (no EULA flag) | NOT without an owner decision: licence text unread, so it fails the "open-source, stated" rule; record as OWNER DECISION D1. |
| **ScyllaDB Alternator** | NOT open source now. ScyllaDB OSS 6.2.x = last AGPL release; 2025.1+ is the ScyllaDB Source-Available Licence (Agreement v1.1, updated 2026-04-12). Free only for "Never Customers" (no paid relationship in the prior 12 months); cap 10 TB and/or 50 vCPU across the organisation; no SaaS/DBaaS, no competing use; modifications assigned to ScyllaDB; use = acceptance; may require a licence key + telemetry; audit right. Alternator's own licence is not stated on its docs page (copyright "all rights reserved"). | YES by use ("using or accessing = accept") | NO. Needs owner acceptance; same shape as db-sqlserver. Not recommended. |
| **LocalStack** | Since 2026-03-23 one image, auth token / account required even for the free Hobby tier (blog.localstack.cloud single-image post; docs "Auth Token"). Whether the old Community repo was archived: third-party claims only. | YES (account + token) | NO. An agent cannot create an account. Rejected. |
| moto (MIT, in-process), Floci, LocalEmu | Only seen in third-party posts; not verified from primary sources. | - | Not evaluated; moto is an in-process Python mock, not a wire-faithful store. |

**Recommendation:** ExtendDB `extenddb-dev` as the module's engine (single container, no JRE, Apache-2.0, no account, SigV4 enforced). Maturity caveat (verify): Docker Hub tags show 0.1.13 (about 2 months ago), 0.1.14, 0.1.15 (20 days), 1.0.0 (19 days), 1.1.0 (10 days). Cassandra's pin policy is "newest patch at least 7 days old": that is **1.0.0** (19 days) today; 1.1.0 is 10 days. The README says PostgreSQL and SQLite backends are Stable, MongoDB Beta, Cassandra Experimental. Owner decisions: D1 (is DynamoDB Local wanted as a second oracle once its licence is read?), D2 (pin 1.0.0 vs 1.1.0).
Fidelity warning for the contract: ExtendDB deviates from DynamoDB (TTL sweep 60 s cycle, 100 items/batch/table, vs DynamoDB's "within 48 h"; transactions rarely raise TransactionConflict on Postgres/SQLite backends; GSI propagation delay 10 ms default; streams have 4 hash shards; an item of 400 KB is refused). DynamoDB Local differences (AWS docs): provisioned throughput ignored (no throttling), Scan parallel segments ignored, no TransactionConflictException, table names case-insensitive, no PITR, no tagging. So the live lane can NEVER prove throttling/hot-partition behaviour; the module ships those as statically checked contract + a fault-injection shim test (section 5).

## 2. Pins and sources
`image.lock` mirrors cassandra's (verified_utc, key=value; digest = multi-arch index digest from `docker buildx imagetools inspect`): `extenddb.image = extenddb/extenddb-dev`, tag `1.0.0` (or 1.1.0, D2), digest = TO FETCH by the owner/implementer with network and Docker (not obtained here: Docker Hub page shows only short per-platform prefixes, e.g. amd64 fbec2e7641c5, arm64 bc3bee12cb6b for 1.0.0). `observability/image.lock` pins Prometheus (promtool) as cassandra does. AWS CLI image for the tools service (`amazon/aws-cli`, pin by digest) and a metrics exporter: ExtendDB metrics endpoint NOT VERIFIED (section 11).
Sources: docs.aws.amazon.com/amazondynamodb/latest/developerguide/ExtendDB.html, ExtendDB.Starting.html, DynamoDBLocal.*.html; github.com/ExtendDB/extenddb; hub.docker.com/r/extenddb/extenddb-dev/tags.

## 3. Module layout (mirror of db-cassandra; language id `dynamodb`, unit path `dynamodb`)
```
prod-new/modules/db-dynamodb/
  module.json                       {"id":"db-dynamodb","unit_kind":"database","placement":{"dynamodb/**":"root","scripts/**":"root"},"units":[{"id":"dynamodb","kind":"database","language":"dynamodb","path":"dynamodb"}]}
  scripts/dynamodb-check.sh         hermetic gate (bash+python3), rules in header, --repin/--batch/--only/--manifest like cassandra-check.sh
  scripts/dynamodb-live.sh          live lane (Docker), own compose project, prints PASS/FAIL + peak MiB
  scripts/tests/dynamodb-selftest.sh  one-or-more mutations per rule, asserted APPLIED
  scripts/tests/dynamodb-neuter.sh    neuters each fail("RULE") and requires the selftest RED
  scripts/tests/dynamodb-live-mutants.sh  manual live-lane mutants (not CI)
  dynamodb/{Makefile,README.md,CLIENT.md,.gitignore,image.lock,compose.yml,compose.observability.yml}
  dynamodb/conf/{extenddb.env.table,limits.table,denials.table}   expected settings; limits = the DynamoDB service limits the checker uses
  dynamodb/schemas/tables.json      THE access-pattern + table contract (section 4)
  dynamodb/access/*.json            one file per access pattern (operation, key condition, filter, consistency, limit)
  dynamodb/migrations/NNNN_*.json   forward-only table/GSI/TTL/stream definitions + migrations/README.md, migrations/destructive/README.md
  dynamodb/bootstrap/{lib.sh,dc.sh,init.sh,migrate.sh,seed.sh,backup.sh,probe.sh,healthcheck.sh,entrypoint.sh,ddbclass.py}
  dynamodb/gates/{access_check.py,classifier.cases,negative/*.json}   static access-pattern gate + refused fixtures
  dynamodb/client/{retry.contract.md,retry_shim.py}   throttling/backoff contract and test shim
  dynamodb/observability/{RUNBOOK.md,required-metrics.txt,external-metrics.txt,image.lock,alerts/dynamodb.rules.yml,alerts/dynamodb.rules.test.yml}
  dynamodb/secrets/{README.md,.gitignore,*.example}   no real-looking values (secret scan)
  dynamodb/backups/{.gitignore,README.md}
```
`ddbclass.py` is the ONE migration/definition classifier imported by both the check and `migrate.sh` (the cassandra `cqlclass.py` pattern). No IAM here (emulator): access control is modelled as IAM policy JSON files under `dynamodb/iam/` that the check parses (least privilege: per-table ARNs, no `dynamodb:*`, no `Scan` for app roles, no `DeleteTable`), a static artefact, not enforced live (extenddb-dev grants every seeded credential full access; STATE this as a limit).

## 4. What the template ships: single-table design contract (`schemas/tables.json` + `access/*.json`)
Checked file, parsed strictly (duplicate keys refused). Fields and the limits the check enforces (AWS service limits, to be VERIFIED against the DynamoDB limits page by the implementer; values below are from the DynamoDB documentation as known, flagged in section 11):
- **Keys**: `pk` and `sk` generic string attributes (`PK`, `SK`); design for entity-overloaded single table; each access pattern names the exact key condition (`PK = :p AND begins_with(SK, :s)` etc). Rule: partition key must be fully bound by equality (analogue of cassandra QUERY rule); `Scan` refused unless the pattern is tagged `-- scan-reviewed: reason`; `Query` must carry `Limit` and paginate through `LastEvaluatedKey` (1 MB page cap per result set); an unbounded `BatchGetItem` (>100 keys) or `TransactWriteItems` (>100 actions) refused.
- **Hot partitions**: a partition key must declare `cardinality` (est. distinct values) and `write_share_max`; the check refuses a monotonic/timestamp-only or low-cardinality key (e.g. a date or a 4-valued status as PK) unless a write-sharding suffix (`#N`, N between 2 and 100) is declared. Per-partition ceilings to document: 3000 RCU / 1000 WCU per partition; adaptive capacity rebalances but does not fix a single hot key. The live lane CANNOT exercise this (emulator ignores capacity): contract-only.
- **Capacity mode**: each table declares `billing: PAY_PER_REQUEST | PROVISIONED`; provisioned requires `autoscaling` min/max/target; on-demand default for unknown load. 
- **Item size**: 400 KB max incl. attribute names; `item_size_bytes_max` per entity declared; seeded fixture items checked below 400 KB; refuse large blobs (store pointer to object store).
- **GSI/LSI**: at most 20 GSIs per table and 5 LSIs; LSI only at table creation and forces a 10 GB item-collection cap per partition key; GSI projections (KEYS_ONLY/INCLUDE/ALL) declared, total projected non-key attributes at most 100 across indexes; GSI reads are eventually consistent only (a pattern with `ConsistentRead=true` on a GSI is refused); GSI keys must be sparse where used as filters; each GSI must be referenced by an access pattern (orphan refused).
- **Consistency**: each pattern declares `consistent_read` true|false; strongly consistent reads cost double and are not available on GSIs/streams; default false, true only with justification text.
- **Conditional writes + idempotency**: every `PutItem` that creates must carry `ConditionExpression attribute_not_exists(PK)`; every update of a versioned entity carries a `version` condition (optimistic locking); a command-id/idempotency-token item pattern (`IDEMP#<id>`, TTL-bounded) is shipped as a worked pattern; `ConditionalCheckFailedException` is classified as a business outcome, not retryable.
- **Transactions**: `TransactWriteItems`/`TransactGetItems` up to 100 items, 4 MB aggregate, one item once per transaction, same Region/account, not across GSIs, 2x WCU cost; `ClientRequestToken` (10 min idempotency window) mandatory; `TransactionCanceledException` reasons (ConditionalCheckFailed, TransactionConflict, ThrottlingError) mapped to retry vs refuse in `client/retry.contract.md`.
- **TTL**: TTL attribute declared per table, epoch-seconds Number; the check requires a TTL on every table whose pattern is `ephemeral` or carries `-- ttl-reviewed: reason`; deletion is background and lazy (up to 48 h on the service, filter expired items client-side with a condition `ttl > :now`); extenddb sweeps every 60 s, so never assert TTL timing live beyond "eventually gone".
- **Streams**: declare `stream_view_type` (KEYS_ONLY|NEW_IMAGE|NEW_AND_OLD_IMAGES) and the consumer; 24 h retention; ordered per item; at-least-once -> consumers must be idempotent (reuse the version attribute); TTL deletions appear as REMOVE records by the service principal.
- **Pagination + backoff**: `client/retry.contract.md` fixes: SDK retries (exponential backoff with full jitter, cap, max attempts, a retry budget), `ProvisionedThroughputExceededException`/`ThrottlingException`/`RequestLimitExceeded` retryable, `UnprocessedItems`/`UnprocessedKeys` re-driven with backoff (never dropped), `ValidationException`/`ConditionalCheckFailed` never retried. `retry_shim.py` is a fault-injection proxy used by the selftest to prove a reference client honours the contract (the emulator never throttles).
- **Schema evolution**: schemaless, so "migration" = table/GSI/TTL/stream definitions plus backfill jobs; GSI add online (backfill cost), GSI/LSI key change = new index; attribute rename needs dual-write + backfill; encode in `migrations/` as forward-only JSON with a ledger table `app_ledger_schema_migrations` guarded by a lock item (`attribute_not_exists` condition + TTL lease, as cassandra's LWT row).

## 5. Hermetic gates (all `bash + python3`, no docker) and the mutation that turns each red
`dynamodb-check.sh` rules (analogues of cassandra's MIGRATION/QUERY/COMPOSE/CONF/OBS/SECRETS/SHELL/DOCS/PIN):
| Rule | Proves | Mutation -> RED |
|---|---|---|
| IMAGE-PIN | compose image == image.lock tag+digest, never `latest`, verified_utc fresh | swap digest / tag to `latest` / age verified_utc |
| COMPOSE | allowlisted keys, 127.0.0.1-only port, read_only, cap_drop ALL, mem limit, no `network_mode: host`, no env secret, every service hardened | publish port on `0.0.0.0` (short + long syntax), add `privileged`, add unhardened service |
| CONF | env table `conf/extenddb.env.table` rows (SigV4 on, in-memory off for durable lane, storage path) | duplicate key, key under wrong section, drop a row |
| TABLE | tables.json parse; key design; GSI/LSI counts; projection limit; billing mode; TTL declared; stream declared | add 21st GSI, LSI after create, date-only PK, missing billing, monotonic PK without shard suffix |
| ACCESS | every access pattern binds PK by equality, has Limit, paginates, no Scan, consistent read not on GSI, `IN`-style batch <= 100 | negative fixtures in `gates/negative/` (scan, no_limit, gsi_consistent, unbound_pk, batch_101, tx_101) must each be refused |
| ITEM | seeded fixtures < 400 KB, attribute-name bytes counted | add a 401 KB fixture |
| WRITE | creates carry attribute_not_exists, updates carry version condition, tx has ClientRequestToken | strip the condition |
| MIGRATION | forward-only, ledger, checksum, classifier allowlist (CreateTable, UpdateTimeToLive, add GSI) ; destructive lane needs `--table T --expect-count N` | add DeleteTable to a normal migration |
| IAM | policies parsed: no `*` action/resource, no Scan/DeleteTable for app roles, roles set-equal to table | add `dynamodb:*` |
| RETRY | contract file lists retryable/non-retryable classes; shim test: bounded attempts + jitter + UnprocessedItems re-drive | make the reference client retry ConditionalCheckFailed |
| OBS | required-metrics vs alert exprs (orphan metric must say `dashboard-only`), rules + promtool test | reference unknown metric |
| SECRETS, SHELL, DOCS, PIN | no password in env/argv; shellcheck-clean; README tokens ("Apache-2.0", "not DynamoDB", "capacity not enforced"); infra files pinned by content, closed file set, `--repin` | edit a pinned file without repin |
`dynamodb-selftest.sh` asserts each mutation APPLIED and RED with its message, control green. `dynamodb-neuter.sh` proves each `fail("RULE")` is killed (cassandra's neuter pattern). Both are wired as suites in `benchmarks/selftest-weights.tsv`.

## 6. Live lane and who runs it
`scripts/dynamodb-live.sh` (Docker; NOT in CI; run by the owner or an agent on a host above the disk floor; the extenddb image needs no licence acceptance so an agent MAY run it, unlike sqlserver's `ACCEPT_EULA`). Unique compose project, 127.0.0.1 port, stack small (single container + tools). Steps: settings read-back, create tables from migrations (ledger + lock), seed, access patterns via AWS CLI (pagination, conditional put refused on duplicate, optimistic-lock conflict, tx all-or-nothing + ClientRequestToken replay returns the same result, TTL item eventually gone, stream record appears), backup/restore drill (export items + sha256 over sorted rows, restore to a fresh table, compare), metrics scrape. `dynamodb-live-mutants.sh` is the manual red proof (break a GSI, drop condition, bind 0.0.0.0, etc). Never claims throttling/hot-partition behaviour (limit stated in README: "capacity is not enforced by the emulator").

## 7. Alert rules worth shipping (`observability/alerts/dynamodb.rules.yml` + `.rules.test.yml`, promtool test)
Two sets. (a) Emulator/dev: scrape failing, exporter absent, restarted, backup stale/metric absent. (b) Production-pattern rules over AWS CloudWatch-style metrics, shipped as templates the operator wires (`external-metrics.txt`): `ThrottledRequests`/`ReadThrottleEvents`/`WriteThrottleEvents` > 0 for 5 m, `UserErrors` rate, `SystemErrors` > 0, `ConditionalCheckFailedRequests` spike ratio, `TransactionConflict` rate, `SuccessfulRequestLatency` p99, `ConsumedWriteCapacityUnits` / provisioned > 0.8 (provisioned tables), `ReplicationLatency` (global tables), stream `IteratorAge` high, TTL `TimeToLiveDeletedItemCount` flat while expired backlog grows. Each with severity+summary+runbook link; metric names VERIFIED against the CloudWatch DynamoDB metrics page by the implementer (not verified here).

## 8. Registration checklist (WIRING; done by the orchestrator, per brief-module-db.md)
- `scripts/assemble.py` FIXED_PATHS (~:262) add `("database","dynamodb"): "dynamodb"`; the SAME row in `prod-new/modules/monorepo-root/scripts/monorepo_check.py` (KINDS ~:33, FIXED_PATHS ~:42); a selftest hard-codes the table length: bump it.
- `monorepo-ci-matrix.py` (~:41), `monorepo-ci.yml` (path regex ~:111, run-step case ~:231), `docs/repo-schema.md`, monorepo-root README.
- `benchmarks/selftest-weights.tsv` (one row per suite), `benchmarks/suite-inputs.tsv`, `_shared/probes/probe-wiring.sh` (~:182-216 exemption rows for module scripts nothing invokes).
- Tests mirroring cassandra: `scripts/tests/assembled-unit-dynamodb-selftest.sh`, `assembled-unit-dynamodb-verify-selftest.sh`, `scripts/tests/lib/assembled-unit.sh` entry, `registration-parity-selftest.sh`, `module-rules-test-selftest.sh`, `monorepo-root-ci-selftest.sh`.
- `prod-architect/cards/` : add a key-value/document-store decision card (cassandra has `leaderless-quorum-stores.md`).

## 9. Implementer task slices (each <= ~40 tool calls, disjoint files; Sonnet; one commit by pathspec)
T1 `image.lock`, `compose.yml`, `dc.sh`, `conf/*.table`, `dynamodb-check.sh` rules IMAGE-PIN/COMPOSE/CONF/SECRETS/SHELL + their selftest cases (fetch digest first).
T2 `schemas/tables.json`, `access/*.json`, `gates/` (access_check.py, negatives, classifier.cases), rules TABLE/ACCESS/ITEM/WRITE + cases.
T3 `migrations/`, `ddbclass.py`, `migrate.sh`, ledger/lock, destructive lane, rule MIGRATION + cases.
T4 `client/` retry contract + shim, `iam/`, rules RETRY/IAM + cases; CLIENT.md.
T5 `observability/*`, alerts + rules test, required-metrics, RUNBOOK, rule OBS + cases; exporter choice (see Q3).
T6 `dynamodb-neuter.sh`, PIN/DOCS rules, README, Makefile, `--repin`, module.json.
T7 `dynamodb-live.sh`, `backup.sh`, `probe.sh`, `dynamodb-live-mutants.sh` (written; run by owner/agent with disk headroom).
T8 WIRING (section 8), one orchestrator task, after T1-T7.
Then `prod-validator` (mutations reverted) and the review-local loop until OK.

## 10. Open questions for the owner
Q1 D1: is DynamoDB Local acceptable as an additional oracle (licence text not found; telemetry on by default)? Q2 D2: pin extenddb 1.0.0 (19 d) or 1.1.0 (10 d)? The project is young (0.1.x to 1.1.0 in about 2 months). Q3: no verified metrics endpoint for extenddb: accept a thin metrics sidecar (own tiny exporter reading healthcheck + file sizes) or ship alerts as AWS-only templates? Q4: should production guidance target AWS-managed DynamoDB (the module as contract + CI only, as sqlserver is "not a production deployment")? Q5: single-table dogma vs multi-table: ship single-table with one multi-table example?

## 11. Sources (URL, fetched 2026-12-07) and NOT verified
docs.aws.amazon.com/amazondynamodb/latest/developerguide/{DynamoDBLocal,DynamoDBLocal.DownloadingAndRunning,DynamoDBLocal.UsageNotes,DynamoDBLocalTelemetry,ExtendDB,ExtendDB.Starting,ExtendDB.Differences}.html; github.com/ExtendDB/extenddb (README) and raw docs/differences-from-dynamodb.md (first 100k of 125k chars read); hub.docker.com/r/extenddb/extenddb-dev/tags, hub.docker.com/r/amazon/dynamodb-local; scylladb.com/scylladb-software-license-agreement, scylladb.com/source-available-faq, docs.scylladb.com Alternator page; web search on LocalStack (blog.localstack.cloud/localstack-single-image-next-steps, docs.localstack.cloud/getting-started/api-key; the GitHub-archived claim is third-party only).
NOT verified: DynamoDB Local's licence text; extenddb image digests, its metrics/health surface, the tail of its differences doc (throttling, item size, adaptive capacity sections); every DynamoDB service limit quoted in section 4 (400 KB, 100 tx items, 4 MB, 20 GSI, 5 LSI, 10 GB collection, 3000/1000 per partition, 100 projected attributes, 24 h streams, 48 h TTL, 10 min token) came from my prior knowledge, NOT from a page fetched today; CloudWatch metric names; Alternator's licence at file level; ExtendDB tests of any kind (no image was pulled).
