# dynamodb/ - DynamoDB design-and-contract unit (second pass: retry contract and migrations ledger)

This is a DESIGN-AND-CONTRACT template for Amazon DynamoDB. The test bed is DynamoDB Local, a developer emulator: it is not DynamoDB
and nothing here pretends it is. The unit ships one table definition as code, an access-pattern table that tests and a gate hold to,
IAM policy documents, and an operator alarm list. The sections "Proven on the emulator", "True only in the service" and "Not provable
here" say exactly which claim lives where. Production is the managed service; this unit is a template and a CI contract, as db-sqlserver is.

- `make check-fast`  static gate (`../scripts/dynamodb-check.sh`), seconds, no docker.
- `make verify`      check-fast + the mutation selftest (`../scripts/tests/dynamodb-selftest.sh`).
- `make test`        the live run (`../scripts/dynamodb-live.sh`): the pinned emulator in a compose project, apply the table, run the behaviour tests.
- manual lane: `../scripts/tests/dynamodb-live-mutants.sh` breaks each guarded behaviour in a copy of the tests (and of `migrate.py` and `probe.py`) and requires red.
- alerts: `observability/alerts/*.rules.yml` with their tests, `observability/RUNBOOK.md`; `make verify` runs promtool on both files (README, "Alerts and the probe").

**What the gate is and is not.** `dynamodb-check.sh` and the behaviour run's recorder guard against honest drift: a pattern silently changed, a Scan slipping into application-path code, a test
that stops exercising what it declares (each pattern must be sent by its own test with its declared operation, index and key/condition expression). They are NOT a sandbox against an author who
deliberately evades them: process spawning by routes the check does not list, dynamic attribute or `sys.modules` tricks and conditions that only run time decides are not refused. The header of the script lists what is refused.

**Emulator choice.** The test bed is DynamoDB Local, the official AWS emulator, because it is the closest to the service's API surface. It is referenced
only by digest and pulled by whoever runs the tests: this repository redistributes nothing from it. Its use is governed by AWS's own terms for DynamoDB Local,
which the user of a generated repo accepts by pulling the image; check those terms before you pull (they are not restated or paraphrased here). Telemetry is on by
default in the image and is disabled in `compose.yml`. The alternative named in the brief is an Apache-2.0 emulator (ExtendDB). Swap point: change the image in
`dynamodb/image.lock` (`dynamodb.image`, `dynamodb.tag`, `dynamodb.digest`) and the same reference on the `image:` line of `dynamodb/compose.yml`, then adapt the `command:` and
`healthcheck:` lines of that service (flags and port are emulator specific); the check's IMAGE-PIN rule pins the image name, so its expected name changes with it. The behaviour tests are
the acceptance test for any replacement: `make test` must stay green, and the differences the new emulator shows (TTL sweep, transaction conflicts, GSI delay) belong in "True only in the service".

Image: `amazon/dynamodb-local:3.3.2@sha256:6ada631ec7aa5fc83446855eb17233e3dad184fec47477e8140c6c569cfe0c86` (index digest; one pull,
238763497 bytes unpacked on linux/arm64, about 228 MiB). The emulator accepts any credentials: the client sends a fixed dummy header with an
all-zero signature, which the real service refuses, and `ddb.py` refuses every host except `dynamodb`, `localhost` and `127.0.0.1`.

## Settings

| setting | value | why |
|---|---|---|
| table | `app_orders`, key `PK` (S) + `SK` (S), one GSI `gsi1_order_id` (`GSI1PK`, `GSI1SK`, INCLUDE `status`; table keys are always projected) | one table, entity-overloaded keys; the GSI answers "order by id" without knowing the customer and returns the keys plus `status` only: a full order is a table `GetItem` (A1); projection INCLUDE, never ALL, because every projected byte is paid again on every write |
| partition key | `CUSTOMER#<id>` or `IDEMP#<token>` | high cardinality, no date, no status, no counter as a partition key: a hot partition cannot be fixed by capacity |
| billing | `PAY_PER_REQUEST` | decision rule: on-demand until traffic is known and spiky; `PROVISIONED` (with auto scaling min/max/target, declared in the file) only when the steady rate is predictable for 4+ weeks and sustained utilisation is above about 30 percent of what you would provision; on-demand still throttles past per-partition limits and past twice the previous peak inside 30 minutes |
| TTL | `expires_at`, Number, epoch seconds, on idempotency items only | stale tokens expire without a delete job; deletion is background work in the service (typically within a few days), so the claim condition `expires_at < :now` and every read filter `expires_at` themselves |
| point-in-time recovery | `true` in the definition | contract only: the emulator answers `UnknownOperationException`, `apply_tables.py` reports `emulator-ignored`; the service-side IaC must set it and an alarm must watch it |
| deletion protection | `true` in the definition | passed on CreateTable; whether the emulator enforces it is not asserted |
| item size | 400 KB maximum, attribute names included | one behaviour test proves the `ValidationException`; blobs belong in an object store with a pointer here |
| query page | `Limit` 10 for the list pattern; the service also caps any result at 1 MB | the pagination test builds both cases |
| image | pinned by digest, `read_only`, non-root `1000:1000`, `cap_drop: ALL`, `no-new-privileges`, 2 cpus, 768m, 256 pids, no published port | the JVM extracts a native library into `/tmp` and maps it, so `/tmp` is a capped `exec,nosuid,nodev` tmpfs (a `noexec` tmpfs fails with "failed to map segment from shared object") |

## Access patterns

Each pattern: operation, key condition (or condition), index, expected item count, cost class, and the behaviour test that exercises it.
`../scripts/dynamodb-check.sh` (rule ACCESS) requires this table to equal `access/patterns.json` and requires each named test, in its syntax tree,
to make the real call with those literal arguments. Every read pattern is a Query or a GetItem: **a Scan is refused** in application code and tests (rule
NO-SCAN). The one exception is an offline job (export, audit), marked on the line with `# offline-job: <reason>` and given the separate
`offline-job` IAM role; no such job ships here.

<!-- access-patterns:begin -->
| id | name | operation | index | key condition | expected items, cost class | test |
|---|---|---|---|---|---|---|
| A1 | get-order | GetItem | table | `PK = :pk AND SK = :sk` | 0 or 1; point read, 1 RCU strongly consistent per 4 KB | test_conditional_write_prevents_lost_update |
| A2 | list-customer-orders-newest-first | Query | table | `PK = :pk AND begins_with(SK, :prefix)` | up to 10 per page, follow LastEvaluatedKey; cost grows with bytes read, not table size | test_pagination_returns_every_item_exactly_once |
| A3 | get-order-by-id | Query | gsi1_order_id | `GSI1PK = :gpk` | 0 or 1; returns the keys and status only, a full order needs A1; index read, eventually consistent only | test_gsi_read_is_eventual_never_read_your_writes |
| A4 | get-customer-profile | GetItem | table | `PK = :pk AND SK = :sk` | 0 or 1; point read | test_transaction_is_all_or_nothing |
| A5 | place-order-with-idempotency-token | TransactWriteItems | table | `attribute_not_exists(PK) OR expires_at < :now` | 3 items together or none (order, token, profile counter); transaction cost, an expired token is reclaimable before TTL deletes it | test_replay_with_same_token_is_refused_and_leaves_no_second_order |
| A6 | update-order-status | UpdateItem | table | `version = :expected` | 1 item or ConditionalCheckFailedException; conditional write | test_conditional_write_prevents_lost_update |
<!-- access-patterns:end -->

Rules the table encodes: a Query binds the partition key by equality and declares its page size; a GSI is read with Query only, never with
`ConsistentRead`; every GSI is used by a pattern (an orphan index taxes every write); creates carry `attribute_not_exists(PK)`; the idempotency token is claimed INSIDE the place-order transaction (a standalone token write could survive a crash between the two writes and point at an order that was never written); updates of a
versioned item carry `version = :expected`; `ConditionalCheckFailedException` is a business outcome and is never retried. Hot partitions are a
text rule: pick a high-cardinality partition key; the per-partition ceiling in the service is about 3000 read and 1000 write capacity units
per second (from AWS documentation, not re-verified here), and adaptive capacity does not rescue one hot key. If a key must be hot, shard it with
a suffix and fan the read out.

## Proven on the emulator

Nine behaviour tests (`../scripts/tests/dynamodb-behaviour-test.py`, python3 standard library, JSON API over urllib, no network beyond the compose
network), measured 2026-12-07 on arm64 under Docker Desktop, about 10 s from `docker compose up` to the verdict (23 s on a cold start):

| test | proves | wall time |
|---|---|---|
| `test_conditional_write_prevents_lost_update` | two writers read version 1; the first conditional update wins, the second is refused and the stored item is the winner's; the control shows an unconditional put DOES overwrite | 0.5 s |
| `test_replay_with_same_token_is_refused_and_leaves_no_second_order` | a second place-order with the same token is cancelled (reasons `[None, ConditionalCheckFailed, None]`), no second order exists, the token still names the first order, the counter moved once | <1 s |
| `test_failed_order_put_leaves_no_token_item` | when the order Put fails (id taken) the transaction is cancelled and NO token item is left: all-or-nothing includes the token | <1 s |
| `test_expired_token_can_be_reclaimed` | a token whose `expires_at` is in the past (TTL has not deleted it yet) does not block a new claim | <1 s |
| `test_transaction_is_all_or_nothing` | a stale profile version cancels the transaction (reasons `[None, None, ConditionalCheckFailed]`) and neither the order nor the token exists | <1 s |
| `test_pagination_returns_every_item_exactly_once` | following `LastEvaluatedKey` terminates and returns every item exactly once, newest first, for 50 (a multiple of the page size) and 53 items; a 1 MB result is paged | 1.9 s |
| `test_gsi_read_is_eventual_never_read_your_writes` | the index read goes through `eventually()` (no read-your-writes assertion); INCLUDE projection returns only the listed attributes; `ConsistentRead` on an index is refused | 0.1 s |
| `test_item_over_400kb_is_refused` | a 400 KB item is refused with `ValidationException`; a 399 KB item lands | 0.1 s |
| `test_apply_is_idempotent_and_ttl_is_declared` | a second apply changes nothing, TTL is enabled on `expires_at`, a changed key schema is refused | 0.1 s |

The client also RECORDS every operation it sends (`ddb.SENT`); a full run fails if any test sent a Scan or if a declared pattern's operation/index was never sent. Non-vacuity (manual lane, `dynamodb-live-mutants.sh`, 10 mutants, each RED): dropping the version condition, the token condition, the transaction condition,
the pagination cursor, a page tail, the oversize payload or the index key each turns its test red. The interleavings are built by hand (read, read, write,
write); nothing depends on two writers overlapping in time.

## True only in the service

These hold in DynamoDB and are stated, not tested:

- GSI reads are eventually consistent: an item can be missing from the index for a while after the write. The emulator is immediately consistent, so a
  test on it cannot show lag and must never assert read-your-writes on a GSI; the test polls to convergence instead.
- TTL deletion is background work: an expired item can stay readable for days (AWS: typically within a few days); filter `expires_at` in every read and in the claim condition. The
  emulator sweeps on its own schedule. Never assert timing.
- Throttling: `ProvisionedThroughputExceededException` / `ThrottlingException`; on-demand throttles at partition limits too. The emulator ignores capacity, so
  the client retry contract (exponential backoff with full jitter, bounded attempts, re-drive `UnprocessedItems`, never retry `ConditionalCheckFailedException`)
  is a second-pass text contract with a fault-injection shim.
- PITR (35-day continuous backup window), deletion protection, encryption at rest (always on), on-demand backups, global tables, streams ordering.
- Conditional-write and transaction atomicity under REAL concurrency: the tests build their interleavings by hand and the emulator serialises requests; the service's behaviour under genuinely overlapping writers (retries, `TransactionConflict`) is not exercised here.
- Transaction limits (AWS documentation, not re-verified here): up to 100 actions and 4 MB per request, no two actions on the same item, and a transaction costs twice a plain write. A `Query`'s `Limit` applies before a filter expression, so a filtered page can come back short or empty with a `LastEvaluatedKey`.
- `TransactionConflict` under contention (the emulator rarely raises it) and the 10-minute `ClientRequestToken` idempotency window of transactions.
- IAM: `iam/*.policy.json` are checked as text (rule IAM): Allow only, no wildcard action or resource, actions inside each role's allowlist (app: GetItem, PutItem,
  UpdateItem, Query, ConditionCheckItem; offline-job: Scan, Query, DescribeTable; migrator: table definition calls, no DeleteTable), resources exactly the table and
  index ARN patterns with `REGION` and `ACCOUNT_ID` placeholders, the index ARN only on Query/Scan, no Condition block. They are never validated against real IAM: no Access Analyzer,
  no policy simulator, and the emulator grants everything. Whether a transaction needs only the per-item actions is per AWS documentation, unverified. A
  `dynamodb:LeadingKeys` condition (per-tenant isolation) is a second-pass decision; the gate refuses any Condition until it is designed.

**Caller contract for a replay.** A place-order that is cancelled with `ConditionalCheckFailed` at the TOKEN item's position (the second action) is a replay, not a failure: the
module's test sends `ReturnValuesOnConditionCheckFailure: ALL_OLD` on the token Put, so the cancellation reason itself carries the stored token item and its `order_id` (the test asserts it on the
emulator); without ALL_OLD the caller reads the token item (`IDEMP#<token>`, strongly consistent) and then fetches the order with A1. A token that was reclaimed after `expires_at` creates a NEW order while
the old order stays: the token TTL must therefore outlast the longest time a client may keep retrying the same request.

The place-order transaction does NOT send the API's own `ClientRequestToken`. That token makes an identical `TransactWriteItems` request idempotent for 10 minutes only and is not a business key. The `IDEMP#<token>` item is the durable, business-level token: it lives until `expires_at` and can be reclaimed after it. The two are independent and can be combined.

## Not provable here

- A hot partition and the per-partition ceilings: the emulator does not enforce capacity (capacity is not enforced), so only the text rule above exists.
- SigV4 verification and credential handling: the emulator accepts any credentials and never checks a signature; the bundled client's dummy header is not SigV4 and cannot reach AWS.
- Encryption, KMS, VPC endpoints, resource policies, backups restore time, cross-region behaviour, cost at volume.
- Real latency, the exact page boundary the service picks, and the throughput of a table that has grown.

## Alarms an operator must create

These are CloudWatch alarms the operator creates in the account that owns the table: this module ships no CloudWatch resource. The Prometheus rules the module DOES ship are the next section; the cloud-metric ones there are the same questions asked through a CloudWatch exporter, and are unverified. Create these in the
account that owns the table (metric names and dimensions read from the CloudWatch DynamoDB metrics page on 2026-12-07: `SystemErrors` and `ThrottledRequests` list "TableName, Operation"; the throttle events list "TableName, GlobalSecondaryIndexName"; `ConsumedReadCapacityUnits` and `ConsumedWriteCapacityUnits` are table-level with TableName only and per index with TableName plus GlobalSecondaryIndexName):

| alarm | metric / source | page when |
|---|---|---|
| throttled requests | `ThrottledRequests` per TableName AND Operation (one alarm per operation, or a metric-math SUM) | sum above 0 for 5 minutes |
| table throttle events | `ReadThrottleEvents`, `WriteThrottleEvents` with dimension TableName (table level) | sum above 0 for 5 minutes |
| GSI throttles | `ReadThrottleEvents` / `WriteThrottleEvents` with dimension `GlobalSecondaryIndexName=gsi1_order_id` | sum above 0 for 5 minutes (a throttled index throttles the base table writes) |
| system errors | `SystemErrors` per TableName AND Operation (one alarm per operation, or a metric-math SUM); an alarm on TableName alone stays in INSUFFICIENT_DATA | sum above 0 for 5 minutes |
| capacity headroom | `ConsumedReadCapacityUnits`, `ConsumedWriteCapacityUnits` against provisioned (provisioned tables only) | above 80 percent for 15 minutes |
| PITR off | AWS Config rule `dynamodb-pitr-enabled` (there is no CloudWatch metric for it) | non-compliant |

## Alerts and the probe

**EMULATOR ONLY: the shipped client is `ddb.py`; it cannot read the real service** (it refuses every endpoint but the compose service and loopback and sends a dummy, non-SigV4 signature). The probe's logic, `probe.collect(read, ...)`, is client-agnostic; reading the service needs a `read` bound to the operator's own SDK client ("Probe series").

A managed service has no process this repository can scrape, and DynamoDB Local does not expose the service's operational metrics (throttling, consumed against provisioned capacity, system errors, replication latency, point-in-time recovery status). So the alerts come in three classes, and the class says how far each is proven. Rules live in `observability/alerts/`, the response to each alert in `observability/RUNBOOK.md` (one section per alert: Symptom, First look, Likely causes, Fix, Do not), the rule-test image in `observability/image.lock` (promtool, pinned by digest; there is no exporter image).

1. **Probe series** (`required-metrics.txt`, rules in `dynamodb.rules.yml`): `bootstrap/probe.py` reads table, index and settings state through DescribeTable, DescribeTimeToLive and DescribeContinuousBackups, compares it with `schemas/orders.table.json`, and reads the migration ledger by GetItem per declared step (never a scan) against `migrations/`. `scripts/dynamodb-live.sh` runs `scripts/tests/dynamodb-probe-test.py` against the emulator: each state-based condition is produced for real and the exported value is compared. `dynamodb-live-mutants.sh` breaks the probe twelve ways (plus a malformed ledger row that must read as `dynamodb_probe_up 0`, never a crash) (every index ACTIVE, ledger ignored, lease clock ignored, drift never computed, a failed read still up ...) and requires red.
2. **Client-metrics contract** (`contract-metrics.txt`, rules in `dynamodb.rules.yml`): `dynamodb_client_*` series the SERVICE that uses this table must export (requests, throttled, system errors, retries, budget exhausted, conditional-check failures, duration histogram). Nothing in this module produces them: promtool on synthetic series only.
3. **Documentation-only** (`cloud-metrics.txt`, rules in `dynamodb-cloud-unverified.rules.yml`): alerts over the metric names prometheus/cloudwatch_exporter is documented to expose (its snake_case label shape: `table_name`, `operation`, `global_secondary_index_name`; YACE labels them `dimension_*` and needs different labels). The capacity rules read the table's own series only (`global_secondary_index_name=""`); index capacity has no rule. NOT RUN HERE: names from documentation knowledge. No exporter, service or AWS call ran; the metric names, the snake_case label names and the 60 s capacity period are unverified, a different exporter renames them, and no live proof exists. They are checked by promtool syntax and unit tests over synthetic series, nothing more.

Classes in the table: `live` = the condition is produced on the emulator and the exported value compared; `hermetic` = the probe's value is proven over a scripted fake of the API and the rule over synthetic series, because the emulator cannot show the state; `promtool-only` = rule over synthetic series; `contract` = client series, promtool only; `docs` = documentation-only. `dynamodb-check.sh` holds this table equal to the rules (same alerts, `for`, severity, class by file and name).

| alert | class | series | for | severity |
|---|---|---|---|---|
| DynamoDBProbeDown | live | `dynamodb_probe_up` | 5m | critical |
| DynamoDBProbeAbsent | promtool-only | `dynamodb_probe_up` (absent) | 10m | critical |
| DynamoDBProbeStale | hermetic | `dynamodb_probe_scrape_timestamp_seconds` | 5m | warning |
| DynamoDBTableMissing | live | `dynamodb_table_present` | 5m | critical |
| DynamoDBTableNotActive | hermetic | `dynamodb_table_active`, `dynamodb_table_present` | 15m | critical |
| DynamoDBIndexNotActive | live | `dynamodb_index_active` | 1h | warning |
| DynamoDBDeletionProtectionOff | live | `dynamodb_setting_drift{setting="deletion_protection"}` | 5m | critical |
| DynamoDBSettingDrift | live | `dynamodb_setting_drift` | 15m | warning |
| DynamoDBMigrationStuck | live | `dynamodb_migration_steps{state="started_expired"}` | 10m | critical |
| DynamoDBMigrationFailed | live | `dynamodb_migration_steps{state="released"}` | 10m | critical |
| DynamoDBMigrationPending | live | `dynamodb_migration_steps{state="pending"}` | 1h | warning |
| DynamoDBMigrationHistoryEdited | live | `dynamodb_migration_checksum_mismatch`, `dynamodb_migration_orphan_rows` | 5m | critical |
| DynamoDBClientThrottling | contract | `dynamodb_client_throttled_total`, `dynamodb_client_requests_total` | 10m | warning |
| DynamoDBClientSystemErrors | contract | `dynamodb_client_system_errors_total`, `dynamodb_client_requests_total` | 5m | critical |
| DynamoDBClientRetriesHigh | contract | `dynamodb_client_retries_total`, `dynamodb_client_requests_total` | 15m | warning |
| DynamoDBClientRetryBudgetExhausted | contract | `dynamodb_client_retry_budget_exhausted_total` | 0m | critical |
| DynamoDBClientConditionalFailuresHigh | contract | `dynamodb_client_conditional_check_failures_total` | 15m | warning |
| DynamoDBClientLatencyHigh | contract | `dynamodb_client_request_duration_seconds_bucket` | 10m | warning |
| DynamoDBClientMetricsAbsent | contract | `dynamodb_client_expected`, `dynamodb_client_requests_total` (absent while a client is declared) | 15m | warning |
| DynamoDBCloudThrottledRequests | docs | `aws_dynamodb_throttled_requests_sum` | 10m | warning |
| DynamoDBCloudSystemErrors | docs | `aws_dynamodb_system_errors_sum` | 5m | critical |
| DynamoDBCloudReadCapacityHigh | docs | `aws_dynamodb_consumed_read_capacity_units_sum`, `aws_dynamodb_provisioned_read_capacity_units_average` | 15m | warning |
| DynamoDBCloudWriteCapacityHigh | docs | `aws_dynamodb_consumed_write_capacity_units_sum`, `aws_dynamodb_provisioned_write_capacity_units_average` | 15m | warning |
| DynamoDBCloudIndexWriteThrottle | docs | `aws_dynamodb_write_throttle_events_sum` | 5m | warning |
| DynamoDBCloudReplicationLatencyHigh | docs | `aws_dynamodb_replication_latency_maximum` | 15m | warning |

Every alert has a firing and a quiet promtool case and a `for:` that matches its meaning (a deletion-protection change pages after 5 minutes; an index build is allowed an hour, TUNABLE, because a real backfill of a large table takes hours; a budget-exhausted write pages at once because its outcome is uncertain). Run the rule tests with `scripts/module-rules-test.sh` (discovers both files, takes the image from `observability/image.lock`) or `make verify`.

## Probe series

What DynamoDB Local 3.3.2 was observed to report, and so what each probe series means HERE:

- `DescribeTable` reports `TableStatus` (ACTIVE: the emulator never showed another value, also while an index builds), `ItemCount` and `TableSizeBytes` (updated at once on the emulator; the service refreshes them about every six hours, so they are dashboard-only), billing mode, key schema, deletion protection and every index with its `IndexStatus`. An index added with UpdateTable shows CREATING right after the call and ACTIVE after about a second on 6 MB of items (the earlier note that the emulator creates an index at once holds only for an empty or tiny table); after a delete it shows DELETING, then is gone. The probe test polls DescribeTable every 50 ms (5 s at most) for the transient state and asserts the probe's value only when DescribeTable shows that state before AND after the probe read; if the emulator finished first the test is reported SKIP ("window not observed"), counted in the footer, never a silent pass.
- `DescribeTimeToLive` reports ENABLED / DISABLED and the attribute; `UpdateTimeToLive` takes effect at once. `UpdateTable` with `DeletionProtectionEnabled` takes effect at once.
- `DescribeContinuousBackups` and `UpdateContinuousBackups` answer `UnknownOperationException`: point-in-time recovery is NOT reported. The probe then exports `dynamodb_setting_reported{setting="point_in_time_recovery"} 0` and NO drift series for it (never a false 0); any other error on that read is a failed read (`dynamodb_probe_up 0`). Its drift is proven over a scripted fake only.
- `UpdateTable` to PROVISIONED answered InternalFailure on the emulator, so billing-mode drift is produced by moving the DECLARATION, not the table.
- The probe is stdlib python bound to `ddb.py`, which refuses every endpoint outside the compose service and loopback and sends a dummy non-SigV4 signature: it CANNOT read the real service. `probe.collect(read, schema, steps, now)` is the pure part and takes any `read(op, payload)`; a deployment that wants these series from the service feeds it a read bound to its own SDK client (needs DescribeTable, DescribeTimeToLive and DescribeContinuousBackups on the table and GetItem on the ledger table; no IAM policy file for that role ships and none was validated against real IAM). Output goes to stdout or, with `--out`, to a file written whole through a temp file and a rename, for a textfile collector.
- Index drift compares each index by name, key schema and projection (type and included attributes); it does not compare anything else about an index (capacity of a provisioned index, for one).
- Migration ledger series: a step is `applied`, `pending` (no row), `started_live` (STARTED, lease running), `started_expired` (STARTED, lease over: a runner died; `migrate.py` takes it over when `lease_until < now`) or `released` (STARTED with `lease_until` 0: its action raised and the claim was released). A step beyond the last file is `orphan_rows`; an applied step whose fingerprint differs from its files is `checksum_mismatch`. The ledger is read by key, so a row deleted from the middle is not seen (as in `migrate.py`).

## What the observability pass does not prove

- That the SERVICE reports the same fields the same way: every probe value was read from DynamoDB Local 3.3.2 only. The service shows UPDATING while an index builds (the emulator keeps the table ACTIVE), so `DynamoDBTableNotActive` is proven over a scripted fake and synthetic series, never on a live table; point-in-time recovery is never read live.
- Any `dynamodb_client_*` series: no service exports them here. The contract is a requirement on the service, the alerts are promtool-tested only, and the client-side counts of throttles and retries were never produced by a real throttle.
- The whole `dynamodb-cloud-unverified.rules.yml`: names, labels, the 60 s period and the unit of ReplicationLatency come from documentation knowledge. No live proof exists.
- That the thresholds and `for:` values suit a real workload: they are starting points (TUNABLE ones say so) with no traffic behind them.
- The probe under load, or against a table with a very large ledger; the CREATING and DELETING windows are about a second on the emulator, so the two live tests that need them can SKIP ("window not observed"; counted, and the mutants lane then reports a not-red mutant instead of a pass). a flake is a finding.
- `scripts/module-rules-test.sh` and the module's `make verify` run promtool for both files; neither proves the alerts fire in a monitoring system that is not Prometheus.

## Retry contract

`bootstrap/retry.py` is the client wrapper. `call_with_retry(op, payload)` decides per error, `batch_write_all` / `batch_get_all` re-drive batch leftovers. The numbers are constants in the file and the check refuses unbounded ones.

| | rule |
|---|---|
| retried | `ThrottlingException`, `ProvisionedThroughputExceededException`, `RequestLimitExceeded`, `InternalServerError`, `ServiceUnavailable`, `TransactionInProgressException`, and a cancelled transaction that names at least one reason code and whose every named code is a conflict or throttle (all-`None`, no reasons, or a failed condition among them: never) |
| never retried | `ValidationException`, `ConditionalCheckFailedException`, `IdempotentParameterMismatchException`, not found, in use, access denied, and ANY code not on the retried list (the list is closed) |
| backoff | capped exponential with full jitter: sleep = random(0, min(`MAX_DELAY_S` 2.0, `BASE_DELAY_S` 0.05 x 2^(attempt-1))) |
| bounds | one call has ONE budget: at most `MAX_ATTEMPTS` 5 sends in total (retries and batch re-drive rounds share them) and no retry starts if the elapsed time of the whole call plus its sleep would pass `TOTAL_DEADLINE_S` 10.0 (the sleep is never started past it) |
| deadline bound | every send carries a transport timeout of min(`ATTEMPT_TIMEOUT_S` 5.0, what is left of the deadline), never below `DEADLINE_OVERSHOOT_S` 0.05: a call ends no later than `TOTAL_DEADLINE_S` + `DEADLINE_OVERSHOOT_S` when the transport honours its timeout (`ddb.call(timeout=)` passes it to urllib's connect and read). Tested on the injected clock |
| writes after a throttle-class error (`NOT_APPLIED`: throttling, throughput exceeded, request limit, a transaction cancelled by a conflict) | the request was rejected, so ANY write may retry |
| writes after an ambiguous error (500, 503, in progress) | it may have landed: a write retries only with a `ClientRequestToken` (transactions) or when the caller passes `idempotent=True`; a `ConditionExpression` alone is NOT enough (`attribute_exists` plus an ADD applies twice); otherwise the first error surfaces untouched |
| batches | `UnprocessedItems` / `UnprocessedKeys` are sent again under the same budget; what is still left raises `UnprocessedRemaining` carrying exactly that work |

`idempotent=True` is the caller's word that a retry cannot apply the write twice (a whole-item put or delete by key, or a conditional write whose caller resolves a later conditional-check failure, as the migration ledger does by reading its claim token); this module cannot judge it.
Proven by `../scripts/tests/dynamodb-retry-test.py`: fifteen hermetic tests with a scripted fake client and an injected sleep, clock and random source (retried then succeeds; jitter spans zero to the cap and the cap holds; attempts bounded; deadline respected, also when one call is slow, and one slow send cannot overshoot it beyond the stated bound; the per-send timeout floor (a send started with the budget spent is still made, once, with exactly `DEADLINE_OVERSHOOT_S`); the end of the budget is a `BudgetExhausted` that says so, with the last error as its cause; a transport error is ambiguous like a 500;
non-retryable not retried; a 15-cell matrix of write x error class; cancellation reasons; one budget across batch rounds in attempts and elapsed time; unprocessed items and keys re-driven, never dropped; the constants are bounded). Each is turned red by a selftest mutation of `retry.py`.

## Migrations ledger

**Emulator-only.** `migrate.py`, `apply_tables.py` and the client under them (`ddb.py`) talk to DynamoDB Local only: the authorization header is a fixed dummy with an all-zero signature (not SigV4) and the endpoint host must be one of three loopback / compose names, so they cannot reach AWS and the real service would refuse them. The IAM policies under `iam/` are a CONTRACT for a future signing client, not something this code exercises. Using migrations in production needs a request-signing client (SigV4, credentials, region, TLS) bound to the same `call` port, with the same operation allowlist, host rules and timeouts; the ledger, the step rules and the exit codes below carry over unchanged.

`bootstrap/migrate.py` applies `migrations/NNNN_name.json` steps in order and records each in a ledger table `app_orders_ledger` (key `step_id`; only the migrator role may reach it). Per step: CLAIM (a conditional put holding a fresh random claim token: no item yet, or a STARTED item whose lease expired),
CHECK (a consistent read must still show our token, STARTED and a lease that outlasts the action's own bound `ACTION_BOUND_S` = `GSI_WAIT_ATTEMPTS` x (`GSI_WAIT_DELAY_S` + one poll call's own bound `POLL_CALL_BOUND_S` = `TOTAL_DEADLINE_S` + `DEADLINE_OVERSHOOT_S`), 663 s, derived from those constants and not the sleeps alone, so `LEASE_S` is 900 s (it was 300 s: a crashed runner now blocks its step up to 15 minutes before another takes it over, or until its claim is released); a shorter lease is first extended to a full term by an update conditional on the claim token, STARTED and an unexpired lease, and a refused renewal stops the run before the action), APPLY (an idempotent action that looks at the real table first; if it fails the claim is released at once, conditional on the token), RECORD (a conditional update on the claim token).
Identity is the claim token, never the runner name (containerised runners are all pid 1 and can share a name). After a retried write a conditional-check failure is ambiguous (our first attempt may have landed behind a lost response): claim and record resolve it with a strongly consistent read and a token compare, so our own landed write is success, not `busy` or `lost`, and someone else's token stays a refusal. A write that runs out of retry budget on an ambiguous error (a 500, a connection reset or refused, a socket timeout: `BudgetExhausted.ambiguous`) gets the same read-back; if nothing is there to read (claim) or the step is still ours and unrecorded (record, renewal), that proves nothing, and the failure itself is raised, never `busy` or `lost`. `migrate.py` prints one `FAILED:` / `REFUSED:` line and exits 1 for a migration error, a budget end, a service error or a transport error, never a traceback.
If the RECORD step fails (the action is applied but unrecorded), the claim is released at once, conditional on the token, and the original error is raised: the next runner claims immediately, re-runs the action (each looks at the real table first, so a re-run converges; one started while the table is still updating can have a write refused with ResourceInUse, fails and is re-run) and records it, instead of the step staying blocked for the 15-minute lease; a release that itself fails prints one line naming the step and never replaces the original error.
Actions: `apply_schema` (the converge in `apply_tables.py`, step 0001; its refusals surface as `FAILED:`, not a bare exit), `create_table`, `create_gsi`, `delete_gsi`.
Index creation and deletion wait for the index state with a bounded poll (`GSI_WAIT_ATTEMPTS` x `GSI_WAIT_DELAY_S`) and fail loudly. A destructive step (`delete_gsi`) refuses without `--allow-destructive`, and the refusal comes before any step of that run is claimed.
A recorded step is refused if its fingerprint changed: the fingerprint is the step JSON plus the sha256 of every file the step applies (for `apply_schema`, `schemas/orders.table.json`), and the refusal names the step and the file; a step that references a file that is missing, or a step file that is not valid JSON, is a `MigrationError` naming the step or file, never a traceback. A ledger row for the step number after the last step file (a deleted file) is refused. History is edited by adding a step.
Run: `python3 bootstrap/migrate.py --endpoint http://dynamodb:8000`. To add a step: add `migrations/000N_name.json` (the next number, no gap) AND its path to the closed file list in `../scripts/dynamodb-check.sh`.
Proven by `../scripts/tests/dynamodb-migrations-test.py` (26 tests): against the emulator, ordered apply that is recorded and never re-applied; a second runner arriving between claim and record is refused and does not skip ahead; two threads race on the claim and no step runs twice; an expired lease is taken over and a live one is not;
two runners with the SAME runner name cannot record over each other (also through `run`); the claim is rechecked before the action, and a lease shorter than the action bound is renewed on the claim token (a stale token is refused, an expired lease is not revived); a failed action releases the claim; a ledger row without a step file; an edited schema file; `apply_tables`' refusal as a normal error; the destructive flag; an edited history. Hermetic: the loader, the bounded index wait, the ledger write conditions, the ambiguous-failure resolution (500 then conditional-check failure, for claim and record, mine and someone else's), and the fingerprint covering the file, the action bound counting every poll call (and the lease outlasting it), transport errors on claim / record / renewal / release resolved by the read-back, and `main`'s one-line failure.
`dynamodb-live-mutants.sh` breaks each of those guards in `migrate.py` and requires its test to turn red.

## What the second pass does not prove

- That the service throttles or fails the way the tests inject it: the errors are objects the test builds with the documented codes; the emulator was never made to throttle, so the wrapper has never seen a real throttle, only a scripted one. Which codes the service uses for "not applied" is taken from its documentation, not observed.
- Transport failures (refused, reset, socket timeout, a broken HTTP exchange) are classified as ambiguous and retried by the rules above, but only against faults the tests INJECT (a fake `send` raising `TimeoutError`, `URLError`, `ConnectionResetError`): never against a real dropped or half-open socket, and an unrelated exception is neither classified nor retried. A transport error raised for a write that may not be repeated reaches the caller as the raw first error. The per-attempt timeout bounds each socket operation (connect, each read), not the wall clock of a send: a server that trickles bytes inside the timeout can stretch one send past the stated deadline bound, and the bound is shown on a transport that gives up when its timeout passes, not on a real socket. `idempotent=True` is a promise only the caller can keep.
- Real index build time and cost: the emulator builds an index in about a second even on 6 MB of items (README, "Probe series"), so the 60-poll bound is a test value; a large table needs a longer, still bounded, wait (the check caps it at 600 polls) and a lease longer than that wait's bound (each poll costs up to one call budget of about 10 s beyond its 1 s sleep, so 60 polls can take 663 s and a poll of a slow service can spend most of its call budget). The bound covers the WAITS of an action, not its other calls (one `UpdateTable` call: up to about 10 s more).
- Lease correctness under clock skew between runners (the lease uses each runner's wall clock). The claim is rechecked and its lease renewed before the action but not during it: a runner whose action outlasts its lease can still be working while another claims; the actions are idempotent and the slow runner's record is refused, but nothing stops both doing the same idempotent work.
- Ledger deletion is detected only for the step number right after the last step file (the ledger is read by key, never scanned); a row deleted from the middle of the ledger shows as a missing record and is simply re-applied.
- The ledger table has no point-in-time recovery, deletion protection or TTL rule (the TABLE rule covers `app_orders` only), and the live migration tests run in one process tree against one emulator.
- The service's own limits on concurrent index changes, and what a failed index build leaves behind.
- `dynamodb:LeadingKeys` conditions, the export/restore drill (PITR and export-to-S3 cannot be drilled on the emulator) and the service-side IaC for PITR and deletion protection remain open. The assembler / monorepo registration and the architect card (`data-model-choice`) were done in the first PR.
- The static rules RETRY, BATCH and MIGRATIONS read text (syntax trees of `retry.py` and `migrate.py`): they keep an honest author honest and are not a sandbox against a deliberate author; behaviour is what the three test files and the manual mutant lane prove.

## Migration allowlist (what a step may be)

A step file is one strict JSON document. The runner (`migrate.load_steps`, and again `run()` for any step handed to it) and the module check call the SAME validation (`validate_step`, `validate_params`): the check imports the unit's own `migrate.py`, so the two cannot disagree; a `migrate.py` that does not import is a finding. Everything outside the list below is a named refusal, not a pass-through.

- The directory: every entry is a regular file (no symlink, no directory, no hidden or backup file, no other extension) named `NNNN_name.json` (`[a-z0-9_]+`), at least one, numbered from 0001 with no gap and no duplicate. A stray entry is REFUSED, never skipped. A file is at most 64 KiB, UTF-8 only (no BOM, no UTF-16), no duplicate key at any depth, no `NaN` / `Infinity`, no float, no integer past 15 digits.
- The document: exactly `step` (= the file number), `name` (= the name in the file name), `action`, `destructive` (true exactly for `delete_gsi`), `params`.
- Actions (closed): `apply_schema` (params `{}`; acts only on the table of `schemas/orders.table.json`, refused for any other target), `create_table` (exactly `key_schema`, `attribute_definitions`, optional `billing_mode` = `PAY_PER_REQUEST`; the attribute definitions are exactly the key attributes; an existing table of another key schema is an error, not a converge), `create_gsi` (exactly `gsi` {`IndexName`, `KeySchema`, `Projection` KEYS_ONLY or INCLUDE with `NonKeyAttributes`; never ALL, never `ProvisionedThroughput`} and `attribute_definitions`; an existing index of another key schema or projection is an error), `delete_gsi` (exactly `index_name`, destructive).
- Names: a table is `[A-Za-z0-9_.-]{1,255}` (the service takes 3 or more), at most 248 characters (its ledger name must fit); `:` and `/` are outside the grammar, so an ARN (another account or region) is never a name. Index names follow the same grammar, attribute names `[A-Za-z0-9_.#$-]{1,255}`.
- The client (`ddb.call`): its operations are the closed set `ddb.OPERATIONS` (14 names); `DeleteTable`, PartiQL, backups, restore, import/export, resource policies, tags and global-table changes are `OperationRefused` before a socket is opened. The endpoint is `http` or `https` on `dynamodb`, `localhost` or `127.0.0.1`, with no credentials in the URL; a redirect is never followed, the environment proxy is ignored, a response is at most 32 MiB and must finish inside the call's own wall-clock timeout, and a body that is not a JSON object is `MalformedResponse`.
- Retry: the closed list is the list of READS (`retry.READ_OPS`); every other operation (CreateTable, UpdateTable, UpdateTimeToLive, a name nobody listed) is a write and is repeated after an uncertain outcome only with `idempotent=True` or a token.
- The apply path (`apply_tables.validate_schema`): deletion protection, point-in-time recovery and TTL true, on-demand billing, no ALL projection, a table name, before any request; an index of that name with another key schema or projection is refused.
- The ledger: a row whose state is not STARTED or APPLIED, or that lacks a checksum or claim token, is refused by name (also the row just past the last step); a table named like the ledger with another key schema is refused.
- Exit codes of `migrate.py`: 0 done, 1 REFUSED (a rule, a destructive step without its flag, an edited history, a bad target, an endpoint outside the emulator), 3 FAILED (unreadable or malformed input, a service or transport error, an action that failed), 2 usage. A caller that tests `!= 0` is right; one that wants to tell them apart can.
- IAM: the module check requires the actions of `iam/migrator.policy.json` to EQUAL the operations literally sent by `migrate.py` and `apply_tables.py` (a grant nobody uses and a call nobody granted are both findings), and `ddb.OPERATIONS` to stay inside the reviewed list.

## What the migration allowlist does not catch

- Nothing here ran against AWS or DynamoDB Local. The client is emulator-only by design (a dummy, unsigned authorization header, no credentials read, none logged): there is no SigV4, no credential source and no region logic to audit, and the real service would refuse the requests.
- The ledger is read by key, never scanned: a row beyond the step right after the last file, or a row deleted from the middle, is not seen (the migrator has no Scan grant). A description that carries no `KeySchema` / `Projection` for an existing table or index is not compared (the service always returns them; a fake need not).
- A step is idempotent only by looking at the real table first; a crash between an applied action and its record is repaired by a re-run, which fails loudly (`ResourceInUse`) if the table is still UPDATING.
- Cost is bounded by the grammar (on-demand only, no capacity in a step, no ALL projection) but not measured: a KEYS_ONLY index on a huge table still costs a build.
- The response deadline is a wall-clock check between reads: a single blocking read is bounded by the per-socket timeout only. TLS for an `https` endpoint is the default verification of the standard library, not tested here.
- Whether the service accepts the index ARN or needs an `index/*` resource for the migrator on `UpdateTable` is not proven; the policy keeps the table ARN alone.
- A deliberate author can still edit `migrate.py` and the check together; the rules keep an honest author honest.
