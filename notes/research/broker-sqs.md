# broker-sqs research note (2026-12-04)

Module id `broker-sqs`, unit kind broker, language `sqs`, unit path `sqs/`. Shape copied from `db-postgres`
(`git show origin/master:prod-new/modules/db-postgres/...`: `image.lock`, `compose.yml`, `observability/{alerts,exporter,RUNBOOK.md,required-metrics.txt,parity-check.sh}`,
`scripts/*-check.sh` + `scripts/tests/*-selftest.sh`, `module.json`).

SQS is managed, so the module has two halves:
- **Half A, local emulator** (ElasticMQ) for dev and CI. Hermetic.
- **Half B, queue definitions as code** (one YAML file, the single source of truth) that render both the emulator
  config and the Terraform variables. Real SQS is provisioned by `infra-terraform`.

## 1. Sources (fetched 2026-12-04 unless marked)

| Source | URL | Taken from it |
|---|---|---|
| SQS best practices (index) | https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/sqs-best-practices.html | Page is only an index (error handling, dedup/grouping, processing/timing). Sub-pages NOT fetched: UNVERIFIED in detail. |
| SQS security best practices | .../sqs-security-best-practices.html | No public queues, no `Principal:"*"`; three roles (admin, producer, consumer); IAM roles not static creds; SSE; enforce HTTPS with `aws:SecureTransport` in the queue policy; VPC endpoints. |
| SQS quotas | .../quotas-messages.html | Message max 1 MiB; retention default 4 d, min 60 s, max 14 d; visibility default 30 s, max 12 h; batch max 10; MessageGroupId max 128 chars; delay max 15 min; policy max 8192 B/20 statements; FIFO 300 TPS per API per partition (3000 msg/s batched) non-high-throughput. |
| DLQ | .../sqs-dead-letter-queues.html | DLQ same account+region; `maxReceiveCount` in redrive policy; redrive allow policy (`allowAll`/`byQueue` up to 10 ARNs/`denyAll`); DLQ retention must exceed source retention (standard: enqueue timestamp is NOT reset); FIFO DLQ resets timestamp; do not DLQ a FIFO queue if order matters. |
| Encryption at rest | .../sqs-server-side-encryption.html | SSE-SQS vs SSE-KMS; SSE encrypts body only (not attributes/metadata); data-key reuse default 300 s (60..86400); queues with SSE require HTTPS+SigV4; AWS-managed key `alias/aws/sqs` cannot cross accounts; messages already queued are not re-encrypted; KMS costs extra. |
| ElasticMQ README | https://github.com/softwaremill/elasticmq | Apache-2.0; HOCON `queues {}`; `fifo`, `dead-letters-queue {name, max-receive-count 1..1000}`, visibility timeout, receive wait, retention, tags; `strict` limit validation default; a SUBSET of the SQS API. |
| ElasticMQ release API | https://api.github.com/repos/softwaremill/elasticmq/releases/latest | Latest = `v2.0.0-rc1` (2026-11-08), a release candidate. Last stable seen on Docker Hub = 1.7.1 (2026-04-05). |
| Docker Hub tags | https://hub.docker.com/v2/repositories/softwaremill/elasticmq-native/tags | Sizes and digests below. |
| LocalStack licensing | https://docs.localstack.cloud/references/licensing/ | Licences are per user and issue an auth token; plans Hobby (non-commercial), Base/Ultimate/Enterprise for commercial (from 2026-03-23). The page does NOT say whether a token-free community image still exists: UNVERIFIED. |
| parliament (PyPI) | https://pypi.org/pypi/parliament/json | 1.6.4, 2025-04-25, "audits your AWS IAM policies". |
| YACE releases | https://api.github.com/repos/prometheus-community/yet-another-cloudwatch-exporter/releases/latest | v0.68.0 (2026-09-30). |

Not fetched (cited from knowledge, mark UNVERIFIED until the implementer fetches): AWS Well-Architected Reliability/Security/Cost pillars
(https://docs.aws.amazon.com/wellarchitected/latest/framework/), CIS AWS Foundations Benchmark
(https://www.cisecurity.org/benchmark/amazon_web_services), AWS SDK retry docs, Terraform `aws_sqs_queue` registry page,
CloudWatch SQS metric list (https://docs.aws.amazon.com/AWSSimpleQueueService/latest/SQSDeveloperGuide/sqs-available-cloudwatch-metrics.html).

## 2. Pinned versions

| Item | Pin | Evidence |
|---|---|---|
| Emulator | **ElasticMQ `softwaremill/elasticmq-native:1.7.1`**, digest `sha256:e4580ab9ad1bd5cd37b4ba04911bc5ccc8cd2d9ab4de56ece65acee71c24e05c` (multi-arch index; amd64 `sha256:e2a11721...7460e`, arm64 `sha256:6778a9a3...8bc5c`) | Docker Hub tags API. Compressed size 32.6 MB. |
| Rejected pin | 2.0.0-rc1 (digest `sha256:27597266...`) | Release candidate: stable-only rule. Revisit when 2.0.0 ships. |
| Exporter | YACE `quay.io/prometheus/yet-another-cloudwatch-exporter:v0.68.0` (image path UNVERIFIED), digest: to be pinned | GitHub API. |
| IAM linter | parliament 1.6.4 (pip, in a pinned container) | PyPI. |
| Support window | ElasticMQ has no LTS policy; UNVERIFIED. SQS itself is managed (no version). |

### Emulator decision: ElasticMQ over LocalStack
- ElasticMQ: Apache-2.0, 33 MB native image, starts in under a second, no account or token, HOCON queue config is declarative (fits "queues as code").
- LocalStack: wider fidelity (IAM-ish, KMS stubs) but licensing now ties use to a per-user auth token and plans, and the image is hundreds of MB (size UNVERIFIED). A CI gate must not need a vendor account. Rejected.
- Limit to state in the README: ElasticMQ does NOT enforce IAM, queue policies, SSE or redrive-allow policy (UNVERIFIED for SSE and redrive-allow; the README does not list them). Those are validated statically (section 9) and are in section 10.

## 3. Secure defaults

Emulator (dev/CI only):
- Bind `127.0.0.1:9324` only; never publish on 0.0.0.0. Compose `read_only: true`, `cap_drop: [ALL]`, `security_opt: [no-new-privileges:true]`, non-root user (image user UNVERIFIED; check at build), pinned digest, `restart: "no"`.
- Dummy credentials are file-mounted secrets, not env literals (value `test`, documented as non-secret).
- Healthcheck: `GET /?Action=ListQueues` on 9324 via the image's tooling; if the native image has no curl, use a sidecar probe script (UNVERIFIED which tools ship in the image).

Real SQS (rendered by Half B, applied by Terraform):
- SSE always on. Default **SSE-SQS** (`sqs_managed_sse_enabled = true`): free, no key policy to manage, no KMS throttling. Use **SSE-KMS with a customer-managed key** only when a compliance rule demands key control or per-key audit in CloudTrail. Never `alias/aws/sqs` across accounts. With KMS: `kms_data_key_reuse_period_seconds = 300` default (higher lowers KMS cost, lower tightens revocation); producer needs `kms:GenerateDataKey` + `kms:Decrypt`, consumer needs `kms:Decrypt`.
- Queue policy: deny `aws:SecureTransport = false` (all principals, all actions); allow only named role ARNs, never `Principal:"*"` without a condition (AWS security best-practices page); add `aws:SourceArn`/`aws:SourceAccount` conditions for service principals (SNS, EventBridge) to stop confused deputy.
- Per-role IAM (rendered per queue, see below): producer = `sqs:SendMessage`, `sqs:GetQueueUrl`; consumer = `sqs:ReceiveMessage`, `sqs:DeleteMessage`, `sqs:ChangeMessageVisibility`, `sqs:GetQueueAttributes`, `sqs:GetQueueUrl`; resource = that queue's ARN, no wildcard. Admin actions (`CreateQueue`, `SetQueueAttributes`, `DeleteQueue`, `PurgeQueue`, `AddPermission`) belong to the Terraform role only.
- DLQ: `redrive_allow_policy = {redrivePermission = "byQueue", sourceQueueArns = [source]}`, DLQ retention 14 d, DLQ is always the same type (FIFO source -> FIFO DLQ).
- Credentials: never static keys. Workloads use IRSA (EKS) or OIDC-federated roles; CI uses GitHub OIDC `AssumeRoleWithWebIdentity`. Lint rejects `AWS_ACCESS_KEY_ID=AKIA...` patterns in the module.
- VPC endpoint (interface) for SQS, endpoint policy limits to the queue ARNs (AWS best-practices page).
- CIS AWS Foundations: no access keys for workloads, CloudTrail on, no public resource policies (UNVERIFIED control numbers; the implementer must fetch the benchmark and cite control ids).

## 4. Operability

Semantics that drive config (all from the fetched quota page unless noted):
- **Standard vs FIFO.** Standard: at-least-once, best-effort order, near-unlimited TPS. FIFO: name ends `.fifo`, exactly-once processing within a 5-minute dedup window (5 min figure UNVERIFIED, not on the fetched page), ordering per `MessageGroupId` (required on FIFO, max 128 chars). Dedup: either explicit `MessageDeduplicationId` or `ContentBasedDeduplication = true` (SHA-256 of body; attributes excluded). Rule: explicit dedup id when the body can legitimately repeat; content-based only when body equality means duplicate. Group id = the ordering key (entity id); one hot group serialises (300 TPS/partition, 3000 msg/s batched; high-throughput mode lifts it).
- **Visibility timeout** default 30 s, max 12 h: set it to at least 6x the p99 processing time (AWS Lambda guidance; UNVERIFIED for plain consumers), and extend with `ChangeMessageVisibility` heartbeats for slow jobs. Too short => duplicate delivery; too long => slow retry after a crash.
- **Long polling** `ReceiveMessageWaitTimeSeconds = 20` on every queue (max 20) and `WaitTimeSeconds=20` per call; short polling only in tests. Client HTTP read timeout must exceed 20 s (use 25-30 s).
- **Retention** default 4 d, set 14 d for DLQ and strictly longer than source (fetched DLQ page).
- **maxReceiveCount** 3-5 typical. Note from the DLQ page: on a standard queue with maxReceiveCount > 3, a message received 3+ times is moved to the back of the queue, which affects `ApproximateAgeOfOldestMessage`.
- **At-least-once => idempotent consumers.** Consumer contract: derive an idempotency key (message business id, or `MessageId` as fallback); `INSERT ... ON CONFLICT DO NOTHING` into a store (Postgres table or Redis `SET NX EX`) in the SAME transaction as the side effect; delete the message only after commit; a duplicate is acked, not retried. TTL of the key >= retention (14 d) + visibility timeout.
- **Batching.** `SendMessageBatch`/`DeleteMessageBatch` max 10 entries, batch entry ids max 80 chars; a 200 response can contain per-entry failures: always inspect `Failed[]` and retry only those. Consumer partial batch failure: delete successes individually, leave failures to reappear (Lambda equivalent: `ReportBatchItemFailures`, UNVERIFIED).
- **Payload** > 1 MiB: store in S3, send pointer (Extended Client libraries exist for Java and Python per the quota page).

Metrics (CloudWatch namespace `AWS/SQS`, dimension `QueueName`; names verified by knowledge, page UNVERIFIED):
| Metric | Alert (proposed) | Reason |
|---|---|---|
| `ApproximateAgeOfOldestMessage` | warn > 300 s for 10 m; page > 900 s (tune to SLO) | consumer lag, the primary SLI |
| `ApproximateNumberOfMessagesVisible` | warn if > N and rising for 15 m | backlog |
| DLQ `ApproximateNumberOfMessagesVisible` | page when > 0 for 5 m | poison messages |
| `NumberOfMessagesSent` vs `NumberOfMessagesDeleted` | warn when sent>0 and deleted==0 for 15 m | consumers dead |
| `NumberOfMessagesReceived` vs `Deleted` ratio | warn when received/deleted > 2 | redelivery churn / visibility too short |
| `ApproximateNumberOfMessagesNotVisible` | warn near 120k (standard in-flight limit, UNVERIFIED figure) | in-flight saturation |
| `NumberOfEmptyReceives` | info | wasted polling, long-poll misconfig |

Prometheus path: **YACE** (preferred: discovery by tag, static period config, one process) or `cloudwatch_exporter`. YACE config `exporter/yace.yml` with `type: AWS/SQS`, `period: 60`, `length: 300`, `statistics: [Maximum]` for age/visible and `[Sum]` for counters; CloudWatch SQS metrics lag 1-5 min (UNVERIFIED figure), so alert `for:` windows must be at least 10 m. Metric names become `aws_sqs_approximate_age_of_oldest_message_maximum` etc. (YACE naming; verify when running). IAM for YACE: `cloudwatch:GetMetricData`, `cloudwatch:ListMetrics`, `tag:GetResources`, read-only.
Alert rules in `observability/alerts/sqs.rules.yml`; `promtool check rules` and `promtool test rules` over `sqs.rules.test.yml` with synthetic series (hermetic). `parity-check.sh` asserts every metric in `required-metrics.txt` appears in the rules and the YACE config (db-postgres pattern).

Backup/restore: SQS has no backup; durability is the service's (multi-AZ). Recovery = DLQ redrive (`StartMessageMoveTask`, UNVERIFIED name) after the fix. Capacity: raise FIFO throughput via high-throughput mode and more group ids; quotas via Service Quotas.

## 5. Client best practices

Common: IRSA/OIDC default credential chain; long polling 20 s; batch 10; delete after success; idempotency store; visibility heartbeat; graceful shutdown (stop receiving, finish in-flight, then exit); set `AWS_ENDPOINT_URL_SQS` (single-service override, supported by current SDKs, UNVERIFIED per SDK) to the emulator in dev only; region explicit.

| Language | Library | Retries | Timeouts | Notes |
|---|---|---|---|---|
| Go | `github.com/aws/aws-sdk-go-v2/service/sqs` + `config` | `retry.NewStandard` (default 3 attempts) or `RetryMode=adaptive`; cap `MaxBackoff` | `http.Client{Timeout: 30s}`; per-call `context.WithTimeout` > 20 s for receive | `config.LoadDefaultConfig` picks IRSA via `AWS_WEB_IDENTITY_TOKEN_FILE` |
| Rust | `aws-sdk-sqs` + `aws-config` | `RetryConfig::standard().with_max_attempts(3)` / `adaptive()` | `TimeoutConfig::builder().operation_timeout(...)`, `operation_attempt_timeout(...)`, read > 20 s | default chain includes web identity; pin crates in Cargo.lock |
| Python | `boto3` (`botocore.config.Config`) | `retries={"mode":"standard"|"adaptive","max_attempts":3}` | `connect_timeout=5, read_timeout=30` | `boto3.client("sqs")`; credentials via env/web identity only |
| Node | `@aws-sdk/client-sqs` v3 | `retryMode: "standard"|"adaptive"`, `maxAttempts: 3` | `requestHandler: new NodeHttpHandler({connectionTimeout:5000, requestTimeout:30000})` | pin exact version, lockfile, min release age per monorepo rule |

Standard vs adaptive: standard = exponential backoff with jitter plus a retry token bucket; adaptive adds client-side rate limiting (experimental in several SDKs; keep standard by default, adaptive only for a throttled single-queue hot path; UNVERIFIED current status per SDK).

## 6. Lint / format / static analysis (all offline)

| Tool | Pin | Checks | Container run |
|---|---|---|---|
| Queue-definition schema | JSON Schema 2020-12 `sqs/queues.schema.json` + `check-jsonschema` (pin at implementation) | `fifo` implies name `.fifo`; FIFO has group-id policy and dedup mode; `wait_time_seconds==20`; `max_receive_count` 1..1000; visibility >= declared `processing_p99_s * 6`; DLQ exists, same type, retention_dlq > retention; every queue has an `sse` mode; no queue named in two places | `docker run --rm --network none` python image, pinned digest |
| Cross-check script `scripts/sqs-defs-check.sh` | repo-local | emulator HOCON and Terraform tfvars are regenerated from `queues.yaml` and diff-clean | same |
| IAM policy lint | **parliament 1.6.4** | syntax, unknown actions/resources, wildcard/privilege-escalation findings, bundled `iam_definition.json` | `pip install parliament==1.6.4` in a pinned image, `--network none` after install. It is the pick: pure Python, bundled service data, no AWS call. Caveat: its README mentions `boto3`; confirm offline by running with network disabled (UNVERIFIED). IAM Access Analyzer `validate-policy` and cfn-policy-validator need AWS: rejected for the gate (use in CI-with-account as extra). |
| Policy rules (repo-local) | script | queue policy has the `aws:SecureTransport=false` deny; no `Principal:"*"` without condition; producer has no Receive/Delete; consumer has no Send; no `sqs:*` | grep/jq or python, offline |
| HOCON/YAML | `yamllint` pinned; HOCON parse by starting ElasticMQ and listing queues | syntax | container |
| terraform fmt/validate on the rendered tfvars | belongs to `infra-terraform` |  |
| Shell | `shellcheck`, `shfmt` as in other modules | scripts |  |
| Prometheus | `promtool check rules`, `promtool test rules` | alerts | `prom/prometheus` pinned digest |

## 7. Testing strategy

- Unit (hermetic): schema check against good/bad fixtures; IAM linter against good/bad policies; promtool rule tests; generator diff-clean.
- Integration (real container, hermetic in CI): start ElasticMQ from `image.lock`; assert `ListQueues` equals `queues.yaml`; send, receive with long poll, let visibility expire and see redelivery, exceed `max-receive-count` and see the message land in DLQ; FIFO ordering within a group and dedup of repeated dedup id (if ElasticMQ implements it: UNVERIFIED); batch with a poison entry shows partial failure handling.
- Contract: per-language consumer sample (`Failed[]` handled, idempotency key insert-before-delete) run against the emulator.
- Failure injection: `docker kill` the consumer mid-message => message reappears after visibility timeout and idempotency store prevents double effect; stop emulator => client retries/timeouts as configured.
- NOT hermetic: see section 10.

## 8. Papers and standards

- AWS Well-Architected, Reliability pillar (decouple, idempotent operations, DLQ) and Security pillar (least privilege, encrypt in transit/at rest): drives sections 3-4 (UNVERIFIED; not fetched).
- CIS AWS Foundations Benchmark: no static workload keys, CloudTrail, no public resource policies (UNVERIFIED control ids).
- Amazon Builders' Library, "Timeouts, retries and backoff with jitter" (UNVERIFIED, not fetched): justifies jittered backoff and bounded attempts.
- Gray/Reuter-style at-least-once + idempotent receiver (Hohpe, Enterprise Integration Patterns, "Idempotent Receiver"): the consumer contract.
- OWASP ASVS V6/V9 (cryptography, communications): TLS enforced. Supply chain: SLSA/OpenSSF pinned digests, lockfiles.

## 9. Proposed module layout (`prod-new/modules/broker-sqs`)

Unit root `sqs/`. Gate and mutation per file.

| File | Gate | Mutation that turns it RED |
|---|---|---|
| `module.json` | module-schema check | drop required `gates` key |
| `sqs/queues.yaml` (source of truth) | schema check `sqs-defs-check.sh` | set `wait_time_seconds: 0`; FIFO name without `.fifo`; remove DLQ |
| `sqs/queues.schema.json` | schema selftest with bad fixtures | loosen `max_receive_count` max; selftest bad fixture then passes => RED |
| `sqs/elasticmq.conf` (generated) | generator diff-clean | hand-edit a queue |
| `sqs/terraform/queues.auto.tfvars.json` (generated, the interface for infra-terraform) | diff-clean + `terraform validate` by infra-terraform | hand-edit |
| `sqs/terraform/README.md` (variable contract) | doc-sync check lists variables | rename a variable |
| `sqs/policies/queue-policy.tmpl.json`, `iam-producer.tmpl.json`, `iam-consumer.tmpl.json` | parliament + policy rules script | delete the SecureTransport deny; add `sqs:*`; give producer `ReceiveMessage` |
| `sqs/image.lock` | `sqs-pin-check.sh` (copy of `db-pin-check`): digest present, tag matches | change digest to a tag only |
| `sqs/compose.yml` | pin check + hardening check (loopback bind, read_only, cap_drop, no-new-privileges) | bind `0.0.0.0`; drop `cap_drop` |
| `sqs/secrets/*.example` (dummy creds) | secrets-not-in-env check | move a value to `environment:` |
| `sqs/observability/yace.yml` | parity-check vs `required-metrics.txt` | remove `ApproximateAgeOfOldestMessage` |
| `sqs/observability/required-metrics.txt` | parity-check | add a metric absent from rules |
| `sqs/observability/alerts/sqs.rules.yml` | `promtool check rules` | break expr syntax |
| `sqs/observability/alerts/sqs.rules.test.yml` | `promtool test rules` | flip a threshold so a firing test fails |
| `sqs/observability/RUNBOOK.md` | runbook-sections check (each alert has a section) | rename an alert |
| `scripts/sqs-defs-check.sh`, `sqs-iam-lint.sh`, `sqs-pin-check.sh`, `sqs-ci-wired.sh`, `sqs-integration-test.sh` | each has a selftest in `scripts/tests/*-selftest.sh` with a mutation block | selftest mutates the guarded input and expects non-zero |
| `scripts/gen-sqs.py` (queues.yaml -> hocon + tfvars) | diff-clean + unit test | change a field mapping |
| `.github/workflows` / CI wiring | `sqs-ci-wired.sh` | remove the step |
| `samples/{go,rust,python,node}` consumer snippets | compile/lint by the matching service module, plus integration test | remove idempotency insert |

Interface to `infra-terraform` (decision): **a generated variables file**, `sqs/terraform/queues.auto.tfvars.json`, with one variable
`queues = map(object({ fifo, content_based_deduplication, visibility_timeout_seconds, receive_wait_time_seconds, message_retention_seconds, max_receive_count, dlq_message_retention_seconds, sse = {mode = "sqs"|"kms", kms_key_arn, data_key_reuse_seconds}, producers = list(role_arn), consumers = list(role_arn), tags }))`.
infra-terraform owns a reusable module `infra/terraform/modules/sqs-queue` that consumes it (resources `aws_sqs_queue`, DLQ, `aws_sqs_queue_redrive_policy`, `aws_sqs_queue_redrive_allow_policy`, `aws_sqs_queue_policy` with the SecureTransport deny, per-role `aws_iam_policy`). broker-sqs ships the variable contract and policy templates; it does not run `terraform`.

## 10. NOT provable locally

- Real IAM evaluation (queue policy + identity policy + SCP), the `aws:SecureTransport` deny actually blocking HTTP, IRSA/OIDC role assumption.
- SSE-SQS/SSE-KMS behaviour, KMS key policy, data-key reuse, KMS throttling.
- Real SQS semantics the emulator may differ on: FIFO dedup window, throughput limits, in-flight limits, redrive-allow enforcement, `StartMessageMoveTask`, exact visibility/long-poll timing.
- CloudWatch metric emission and lag, YACE scraping real CloudWatch (promtool tests only prove the rules on synthetic series), CloudWatch alarm/SNS paths.
- `terraform plan/apply` against AWS; Access Analyzer validation; CIS benchmark scan of a live account.
- Cost (KMS requests, API calls).

## UNVERIFIED summary
LocalStack community-image status and image size; ElasticMQ non-root user, healthcheck tooling, FIFO dedup/SSE/redrive-allow support; YACE image path and metric names; CloudWatch metric list and lag; FIFO 5-minute dedup figure; in-flight limits; CIS control ids; Well-Architected citations; SDK retry-mode status; parliament offline behaviour.
