# dynamodb/ - DynamoDB design-and-contract unit (first pass)

This is a DESIGN-AND-CONTRACT template for Amazon DynamoDB. The test bed is DynamoDB Local, a developer emulator: it is not DynamoDB
and nothing here pretends it is. The unit ships one table definition as code, an access-pattern table that tests and a gate hold to,
IAM policy documents, and an operator alarm list. The sections "Proven on the emulator", "True only in the service" and "Not provable
here" say exactly which claim lives where. Production is the managed service; this unit is a template and a CI contract, as db-sqlserver is.

- `make check-fast`  static gate (`../scripts/dynamodb-check.sh`), seconds, no docker.
- `make verify`      check-fast + the mutation selftest (`../scripts/tests/dynamodb-selftest.sh`).
- `make test`        the live run (`../scripts/dynamodb-live.sh`): the pinned emulator in a compose project, apply the table, run the behaviour tests.
- manual lane: `../scripts/tests/dynamodb-live-mutants.sh` breaks each guarded behaviour in a copy of the tests and requires red.

**Licence (owner decision D1, open).** DynamoDB Local is free to download for development and testing per AWS; no licence text was found on the
AWS pages or the Docker Hub page, so it is NOT verified to be open source, which the house rule for database engines asks. The brief recommends
ExtendDB (Apache-2.0, an AWS-maintained DynamoDB-API adapter) as the engine and DynamoDB Local as a possible second oracle; this first pass
uses DynamoDB Local as instructed and records the open question in `image.lock`. Telemetry is on by default in the image and is disabled in `compose.yml`.

Image: `amazon/dynamodb-local:3.3.2@sha256:6ada631ec7aa5fc83446855eb17233e3dad184fec47477e8140c6c569cfe0c86` (index digest; one pull,
238763497 bytes unpacked on linux/arm64, about 228 MiB). The emulator accepts any credentials: the client sends a fixed dummy header with an
all-zero signature, which the real service refuses, and `ddb.py` refuses every host except `dynamodb`, `localhost` and `127.0.0.1`.

## Settings

| setting | value | why |
|---|---|---|
| table | `app_orders`, key `PK` (S) + `SK` (S), one GSI `gsi1_order_id` (`GSI1PK`, `GSI1SK`, INCLUDE `customer_id`, `status`) | one table, entity-overloaded keys; the GSI answers "order by id" without knowing the customer; projection INCLUDE, never ALL, because every projected byte is paid again on every write |
| partition key | `CUSTOMER#<id>` or `IDEMP#<token>` | high cardinality, no date, no status, no counter as a partition key: a hot partition cannot be fixed by capacity |
| billing | `PAY_PER_REQUEST` | decision rule: on-demand until traffic is known and spiky; `PROVISIONED` (with auto scaling min/max/target, declared in the file) only when the steady rate is predictable for 4+ weeks and sustained utilisation is above about 30 percent of what you would provision; on-demand still throttles past per-partition limits and past twice the previous peak inside 30 minutes |
| TTL | `expires_at`, Number, epoch seconds, on idempotency items only | stale tokens expire without a delete job; deletion is background work in the service, so reads filter `expires_at` themselves |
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
| A1 | get-order | GetItem | table | `PK = :pk AND SK = :sk` | 0 or 1; point read, 0.5 RCU eventually consistent per 4 KB | test_conditional_write_prevents_lost_update |
| A2 | list-customer-orders-newest-first | Query | table | `PK = :pk AND begins_with(SK, :prefix)` | up to 10 per page, follow LastEvaluatedKey; cost grows with bytes read, not table size | test_pagination_returns_every_item_exactly_once |
| A3 | get-order-by-id | Query | gsi1_order_id | `GSI1PK = :gpk` | 0 or 1; index read, eventually consistent only | test_gsi_read_is_eventual_never_read_your_writes |
| A4 | get-customer-profile | GetItem | table | `PK = :pk AND SK = :sk` | 0 or 1; point read | test_transaction_is_all_or_nothing |
| A5 | claim-idempotency-token | PutItem | table | `attribute_not_exists(PK)` | exactly one winner per token; conditional write, a refused condition is still billed | test_idempotent_write_with_client_token |
| A6 | place-order | TransactWriteItems | table | `attribute_not_exists(PK)` | 2 items together or none; twice the write cost | test_transaction_is_all_or_nothing |
| A7 | update-order-status | UpdateItem | table | `version = :expected` | 1 item or ConditionalCheckFailedException; conditional write | test_conditional_write_prevents_lost_update |
<!-- access-patterns:end -->

Rules the table encodes: a Query binds the partition key by equality and declares its page size; a GSI is read with Query only, never with
`ConsistentRead`; every GSI is used by a pattern (an orphan index taxes every write); creates carry `attribute_not_exists(PK)`; updates of a
versioned item carry `version = :expected`; `ConditionalCheckFailedException` is a business outcome and is never retried. Hot partitions are a
text rule: pick a high-cardinality partition key; the per-partition ceiling in the service is about 3000 read and 1000 write capacity units
per second (from AWS documentation, not re-verified here), and adaptive capacity does not rescue one hot key. If a key must be hot, shard it with
a suffix and fan the read out.

## Proven on the emulator

Seven behaviour tests (`../scripts/tests/dynamodb-behaviour-test.py`, python3 standard library, JSON API over urllib, no network beyond the compose
network), measured 2026-12-07 on arm64 under Docker Desktop, about 23 s from `docker compose up` to the verdict:

| test | proves | wall time |
|---|---|---|
| `test_conditional_write_prevents_lost_update` | two writers read version 1; the first conditional update wins, the second is refused and the stored item is the winner's; the control shows an unconditional put DOES overwrite | 0.5 s |
| `test_idempotent_write_with_client_token` | a second claim of the same token is refused and the refusal returns the stored first result | 0.1 s |
| `test_transaction_is_all_or_nothing` | a transaction with a stale-version second item is cancelled with reasons `[None, ConditionalCheckFailed]` and the first item is not written | 0.5 s |
| `test_pagination_returns_every_item_exactly_once` | following `LastEvaluatedKey` terminates and returns every item exactly once, newest first, for 50 (a multiple of the page size) and 53 items; a 1 MB result is paged | 1.9 s |
| `test_gsi_read_is_eventual_never_read_your_writes` | the index read goes through `eventually()` (no read-your-writes assertion); INCLUDE projection returns only the listed attributes; `ConsistentRead` on an index is refused | 0.1 s |
| `test_item_over_400kb_is_refused` | a 400 KB item is refused with `ValidationException`; a 399 KB item lands | 0.1 s |
| `test_apply_is_idempotent_and_ttl_is_declared` | a second apply changes nothing, TTL is enabled on `expires_at`, a changed key schema is refused | 0.1 s |

Non-vacuity (manual lane, `dynamodb-live-mutants.sh`, 7 mutants, each RED): dropping the version condition, the token condition, the transaction condition,
the pagination cursor, a page tail, the oversize payload or the index key each turns its test red. The interleavings are built by hand (read, read, write,
write); nothing depends on two writers overlapping in time.

## True only in the service

These hold in DynamoDB and are stated, not tested:

- GSI reads are eventually consistent: an item can be missing from the index for a while after the write. The emulator is immediately consistent, so a
  test on it cannot show lag and must never assert read-your-writes on a GSI; the test polls to convergence instead.
- TTL deletion is background work: an expired item can remain readable for up to days (AWS documents "within 48 hours" as a typical bound, not re-verified here). The
  emulator sweeps on its own schedule. Never assert timing; filter on `expires_at` in the read.
- Throttling: `ProvisionedThroughputExceededException` / `ThrottlingException`; on-demand throttles at partition limits too. The emulator ignores capacity, so
  the client retry contract (exponential backoff with full jitter, bounded attempts, re-drive `UnprocessedItems`, never retry `ConditionalCheckFailedException`)
  is a second-pass text contract with a fault-injection shim.
- PITR (35-day continuous backup window), deletion protection, encryption at rest (always on), on-demand backups, global tables, streams ordering.
- `TransactionConflict` under contention (the emulator rarely raises it) and the 10-minute `ClientRequestToken` idempotency window of transactions.
- IAM: `iam/*.policy.json` are checked as text (rule IAM): Allow only, no wildcard action or resource, actions inside each role's allowlist (app: GetItem, PutItem,
  UpdateItem, Query, ConditionCheckItem; offline-job: Scan, Query, DescribeTable; migrator: table definition calls, no DeleteTable), resources exactly the table and
  index ARN patterns with `REGION` and `ACCOUNT_ID` placeholders, the index ARN only on Query/Scan, no Condition block. They are never validated against real IAM: no Access Analyzer,
  no policy simulator, and the emulator grants everything. Whether a transaction needs only the per-item actions is per AWS documentation, unverified. A
  `dynamodb:LeadingKeys` condition (per-tenant isolation) is a second-pass decision; the gate refuses any Condition until it is designed.

## Not provable here

- A hot partition and the per-partition ceilings: the emulator does not enforce capacity (capacity is not enforced), so only the text rule above exists.
- SigV4 verification and credential handling: the emulator accepts any credentials and never checks a signature; the bundled client's dummy header is not SigV4 and cannot reach AWS.
- Encryption, KMS, VPC endpoints, resource policies, backups restore time, cross-region behaviour, cost at volume.
- Real latency, the exact page boundary the service picks, and the throughput of a table that has grown.

## Alarms an operator must create

No `observability/alerts` rules ship. The repo's convention for series that come from outside an exporter (`external-metrics.txt`, as in db-postgres and
db-mongo) covers series the module's own scrape path produces; CloudWatch metrics need a CloudWatch exporter or CloudWatch Alarms, neither of which this module ships. Create these in the
account that owns the table (metric names from memory of the CloudWatch DynamoDB documentation, to be verified at wiring time):

| alarm | metric / source | page when |
|---|---|---|
| throttled requests | `ThrottledRequests` (and `ReadThrottleEvents`, `WriteThrottleEvents`) per table | sum above 0 for 5 minutes |
| GSI throttles | `ReadThrottleEvents` / `WriteThrottleEvents` with dimension `GlobalSecondaryIndexName=gsi1_order_id` | sum above 0 for 5 minutes (a throttled index throttles the base table writes) |
| system errors | `SystemErrors` | sum above 0 for 5 minutes |
| capacity headroom | `ConsumedReadCapacityUnits`, `ConsumedWriteCapacityUnits` against provisioned (provisioned tables only) | above 80 percent for 15 minutes |
| PITR off | AWS Config rule `dynamodb-pitr-enabled` (there is no CloudWatch metric for it) | non-compliant |

## Second pass must

Retry contract and fault-injection shim; `dynamodb:LeadingKeys` decision; migrations ledger for table changes; export/restore drill (PITR cannot be drilled here, export-to-S3 cannot either); owner decisions D1 (licence, ExtendDB as oracle) and the
service-side IaC for PITR and deletion protection; assembler and monorepo wiring (`FIXED_PATHS`, the CI matrix, `assembled-unit` rows); a decision card under `prod-architect/cards`.
