# Research: broker-kafka (unit kind broker, language kafka, unit path `kafka`)

Date 2026-12-04. Shape copied from `prod-new/modules/db-postgres` (origin/master): `db/{compose.yml,image.lock,conf,bootstrap,observability/{alerts,exporter,RUNBOOK.md,required-metrics.txt,parity-check.sh},secrets}`, `scripts/*-check.sh`, `scripts/tests/*-selftest.sh`.
Tool-call budget (30) respected. Everything marked FETCHED was read this session; everything else is UNVERIFIED.

## 1. Sources

| URL | Taken from it | Status |
|---|---|---|
| https://kafka.apache.org/community/downloads/ | Supported releases: 4.4.0 (2026-10-22) with `apache/kafka:4.4.0` and `apache/kafka-native:4.4.0`; list also shows 4.3.2, 4.2.2, 4.3.1, 4.3.0, 4.2.1, 4.2.0, 4.1.2 | FETCHED |
| https://hub.docker.com/v2/repositories/apache/kafka/tags (name=4.) | Tag digests (below). 4.4.0 pushed 2026-10-22 | FETCHED |
| https://kafka.apache.org/44/operations/kraft/ | `process.roles` should be `broker` or `controller`, not both; "Combined mode can be used in development environments, but it should be avoided in critical deployment environments"; 3+ controllers for redundancy; `controller.quorum.bootstrap.servers` (dynamic quorum, KIP-853, `controller.quorum.voters` deprecated); `kafka-storage.sh random-uuid` + `format` | FETCHED |
| https://kafka.apache.org/44/security/authorization-and-acls/ | `allow.everyone.if.no.acl.found` default is false; `=true` "mainly useful for development"; keep false in production; KRaft principal forwarding (admin requests go via broker to controller using first `controller.listener.names` listener) | FETCHED |
| https://kafka.apache.org/44/configuration/broker-configs/ | `min.insync.replicas` doc: RF 3 + min.insync 2 + `acks=all` is the recommended durable trio; note that semantics change when Eligible Leader Replicas (ELR) is enabled | FETCHED |
| https://kafka.apache.org/44/operations/monitoring/ | JMX names `kafka.controller:type=KafkaController,name=ActiveControllerCount`, `...ControllerStats,name=UncleanLeaderElectionsPerSec`, consumer `records-lag-max`, "under minIsr / at minIsr partitions" gauges | FETCHED (grep slice; UnderReplicatedPartitions and OfflinePartitionsCount bean names are from the same page family but were NOT visible in my slice: UNVERIFIED) |
| https://github.com/danielqsj/kafka_exporter (README, API) | v1.12.0 released 2026-12-03, not archived. Metrics: `kafka_brokers`, `kafka_topic_partitions`, `kafka_topic_partition_current_offset`, `_oldest_offset`, `_in_sync_replica`, `_leader`, `_leader_is_preferred`, `_replicas`, `_under_replicated_partition`; README points to the JMX exporter for broker-internal metrics. Consumer-group lag metrics exist (`kafka_consumergroup_lag`): from memory, UNVERIFIED in this slice | FETCHED |
| https://github.com/prometheus/jmx_exporter | v1.7.0 (2026-10-06), docs at prometheus.github.io/jmx_exporter; Java agent form | FETCHED (release + README) |
| https://github.com/twmb/franz-go | BSD-3, latest tag v1.22.4, full EOS/transactions (KIP-98, 447, 890), KIP-848 supported, README KIP table | FETCHED |
| https://github.com/fede1024/rust-rdkafka | v0.40.0 (2026-11-21), active (push 2026-12-02) | FETCHED (API) |
| https://github.com/confluentinc/confluent-kafka-python | v2.16.2 (2026-11-18), active | FETCHED (API) |
| https://github.com/confluentinc/confluent-kafka-javascript | v1.11.1 (2026-12-03), active; it is the successor of the librdkafka-based node client | FETCHED (API) |
| https://github.com/tulios/kafkajs | latest release v2.2.4 (2023-02-27), last push 2024-08-02, not archived, README says "small group of volunteers". Effectively unmaintained | FETCHED (API+README) |
| https://github.com/edenhill/kcat | latest release tag 1.7.0 (2021-08-23): stale, no new release in 5 years | FETCHED (API) |
| https://jepsen.io/analyses | Lists Redpanda 21.10.1 (2022-04-29); the only Kafka entry is the 2013 aphyr "Call Me Maybe: Kafka" (0.8 beta). There is NO 2022 Jepsen Kafka analysis: the user's premise is wrong, the 2022 one is Redpanda | FETCHED |
| prometheus/prometheus v3.16.0, bufbuild/buf v1.76.0 | Latest releases for promtool and buf pins | FETCHED (API) |

Papers (not fetched, cited from memory, UNVERIFIED as text):
- Kreps, Narkhede, Rao, "Kafka: a Distributed Messaging System for Log Processing", NetDB 2011. Implication: log-structured, pull-based, consumer-tracked offsets; durability depends on replication added later, so config must set it.
- KIP-500 (replace ZooKeeper with a self-managed metadata quorum), KIP-595 (Raft protocol for the metadata log), KIP-853 (dynamic quorum). Implication: controllers are a Raft quorum; losing a majority of controllers stops metadata changes; use 3 (or 5), never 2.
- Ongaro and Ousterhout, "In Search of an Understandable Consensus Algorithm" (Raft, 2014). Implication: odd quorum sizes, majority commit.
- KIP-98 (idempotent producer and transactions), KIP-447, KIP-890. Implication: EOS is only Kafka-to-Kafka (read-process-write inside one transaction); side effects outside Kafka still need idempotent handlers.
- Jepsen, Redpanda 21.10.1 (2022): found issues around transactions/idempotence and a Raft bug in a non-Kafka implementation. Implication for the template: test our durability claims by failure injection, not by trusting the config (see section 7).

## 2. Pinned versions

- Apache Kafka **4.4.0** (released 2026-10-22), KRaft only (ZooKeeper removed in 4.0). Support window: the download page lists 4.4/4.3/4.2/4.1 under "Supported releases"; project goal is 3 releases/year, bug-fix releases only for supported ones. Exact EOL dates: UNVERIFIED (not on the page slice).
- Image: `apache/kafka:4.4.0`, **digest `sha256:833b867a9585a141da455dc2b57431c65cbccb27f11c91f694444cca9f777e0f`** (fetched from Docker Hub tag list; it is the manifest-list digest, same value as 4.4.0-rc4, so confirm with `docker buildx imagetools inspect` at wiring time). Fallback line: 4.3.2 `sha256:852a0d49fc4e656b022e7f23785411802c9a088c78a7c5e39f33969de9c227a7`.
- Do NOT use `apache/kafka-native` (GraalVM, documented as for dev/test); JVM image for prod parity.
- Exporter: `danielqsj/kafka_exporter` v1.12.0 (digest: to be pinned); `jmx_exporter` javaagent 1.7.0 (jar sha256: to be pinned from Maven Central).
- promtool from Prometheus v3.16.0 (as db-postgres does for its rules test; reuse its pinned prometheus image if present).
- buf v1.76.0 (digest: to be pinned). kcat 1.7.0 is stale: prefer `kafka-*.sh` tools inside the broker image for smoke tests (no extra supply chain), and franz-go `kcl` as an optional second tool (UNVERIFIED version).

## 3. Secure defaults

Listener plan (one compose, three listeners):
- `CLIENT` (SASL_SSL, port 9092): SCRAM-SHA-512 users for app clients; mTLS is the alternative (`ssl.client.auth=required`, principal from cert DN via `ssl.principal.mapping.rules`). Recommend SCRAM for the template (secrets are files, rotation is a `kafka-configs.sh --alter` call, no per-client PKI); document mTLS as option B.
- `INTERNAL` (SSL or SASL_SSL, port 9093 on brokers): inter-broker, `security.inter.broker.protocol=SSL` with `ssl.client.auth=required`.
- `CONTROLLER` (SSL, port 9094): `controller.listener.names=CONTROLLER`, `listener.security.protocol.map` entries; controller-to-controller mTLS.
- Dev single node: still SASL_SSL on CLIENT (so the template does not teach plaintext); self-signed CA generated by a `tls-init.sh` like db-postgres'.

Authorization:
- `authorizer.class.name=org.apache.kafka.metadata.authorizer.StandardAuthorizer` (the KRaft authorizer), `allow.everyone.if.no.acl.found=false` (FETCHED: default false, true is dev only), `super.users=User:admin` only for the admin principal, no wildcard ACLs by default.
- Per-service principal ACLs generated from the topic spec: producer gets `WRITE`+`DESCRIBE` on its topic (+ `IDEMPOTENT_WRITE` on cluster; with transactions also `WRITE`/`DESCRIBE` on its `transactional.id` prefix), consumer gets `READ`+`DESCRIBE` on topic and `READ` on its group prefix.
- `auto.create.topics.enable=false` (FETCHED that the property exists; set false so topics only come from code), `delete.topic.enable` left true but only admin has `DELETE`.
- SCRAM credentials bootstrap in KRaft: `kafka-storage.sh format --add-scram 'SCRAM-SHA-512=[name=admin,password=...]'` (from memory, UNVERIFIED flag syntax; check `--help` in the image before wiring).

Secrets and supply chain:
- Passwords as files (`secrets/*.example` + gitignored real ones), mounted as docker secrets, referenced with `file:` config providers (`FileConfigProvider`) so passwords never appear in env or `ps`. Same pattern as db-postgres.
- Image pinned by digest in `image.lock`, verified by a pin-check script (copy `db-pin-check.sh`). Exporters pinned the same way. Minimum release age: do not bump the pin to a release younger than 14 days unless it fixes a CVE.
- No host ports except localhost (`127.0.0.1:9092`). Compose network internal for 9093/9094.
- Run non-root (image runs as `appuser`; UNVERIFIED uid), read_only rootfs with tmpfs for `/tmp`, `cap_drop: ALL`, `no-new-privileges`.

Topology:
- Dev: ONE combined-mode node (`process.roles=broker,controller`), RF=1, `min.insync.replicas=1`, `offsets.topic.replication.factor=1`, `transaction.state.log.replication.factor=1`, `transaction.state.log.min.isr=1` (FETCHED from the image README: internal topics default to RF 3 and the single node must override). Marked loudly as dev only; a check rejects the dev override file in a prod profile.
- Prod reference (compose profile `prod-like` and the K8s/Terraform docs): 3 dedicated controllers (`process.roles=controller`, dynamic quorum `controller.quorum.bootstrap.servers`) + 3 brokers, RF 3, min ISR 2. 3 brokers across 3 failure domains with `broker.rack` (rack-aware replica placement).

## 4. Operability

Health/readiness:
- Broker: `kafka-broker-api-versions.sh --bootstrap-server ... --command-config` (authenticated) as healthcheck, or `kafka-metadata-quorum.sh ... describe --status` for controllers. Do not use a bare TCP check (listener up before metadata is loaded).
- Readiness for apps: topic exists with expected partitions (see lint) and ISR = RF.

Durability configuration (broker defaults AND per-topic, both checked):
- `default.replication.factor=3`, `min.insync.replicas=2`, `unclean.leader.election.enable=false` (default is false in recent versions; set explicitly and lint it, because a topic-level override can flip it), `offsets.topic.replication.factor=3`, `transaction.state.log.replication.factor=3`, `transaction.state.log.min.isr=2`, `num.partitions` default 1 (forces explicit partition choice).
- Producer: `acks=all`, `enable.idempotence=true` (default in modern clients), `max.in.flight.requests.per.connection<=5`, `delivery.timeout.ms` bounded, `retries` large (delivery timeout governs). Transactions: `transactional.id` stable per logical instance, `isolation.level=read_committed` on consumers.
- Retention declared per topic: `retention.ms`, `retention.bytes`, `cleanup.policy` (`delete` or `compact`), `max.message.bytes`, `segment.bytes`.
- Disk: log dirs on a named volume; alert on free disk. Capacity knobs: `num.network.threads`, `num.io.threads`, `log.segment.bytes`, `socket.request.max.bytes`, quotas (`producer_byte_rate`, `consumer_byte_rate`, `request_percentage` per user via `kafka-configs.sh`).

Exporter decision: use BOTH, each for what it is good at.
- JMX exporter javaagent (v1.7.0) on each broker/controller: broker-internal metrics (under-replicated, offline, controller, request latency, ISR shrinks/expands). Rules file allowlist-based (`rules:` with explicit patterns, `lowercaseOutputName: true`) so cardinality is bounded; a parity check compares emitted names to `required-metrics.txt`, as `parity-check.sh` does in db-postgres.
- `kafka_exporter` (danielqsj, v1.12.0) as a sidecar: consumer-group lag and topic offsets, which the JMX side does not give per group. Run with its own SASL user holding only `DESCRIBE` on topics and groups plus `DESCRIBE` cluster.
- Rationale: kafka_exporter alone cannot see request latency or controller state; JMX alone has no group lag by partition (client-side `records-lag-max` exists but is per client).

The metrics that matter (names: JMX bean, then the Prometheus name after the rules file; the Prometheus names are OURS and decided in the rules file, so they are a design, not a fact):

| # | Signal | Source | Alert | Threshold basis |
|---|---|---|---|---|
| 1 | `UnderReplicatedPartitions` (kafka.server:type=ReplicaManager) | JMX | >0 for 5m, warning; >0 for 15m, page | Kafka monitoring guide, standard (bean name UNVERIFIED in slice) |
| 2 | `OfflinePartitionsCount` (kafka.controller:type=KafkaController) | JMX | >0 for 1m, page | no leader = unavailable |
| 3 | `ActiveControllerCount` (FETCHED bean) summed over controllers | JMX | `sum != 1` for 2m, page | exactly one active controller |
| 4 | `UnderMinIsrPartitionCount` ("under minIsr" gauge, FETCHED text) | JMX | >0 for 1m, page: producers with acks=all are failing | monitoring page |
| 5 | `UncleanLeaderElectionsPerSec` (FETCHED bean) | JMX | any increase, page | must be 0 with unclean off |
| 6 | Consumer group lag `kafka_consumergroup_lag` | kafka_exporter | lag growing for 10m AND >N, warning (N per topic from the spec) | no universal threshold: derive from topic SLO |
| 7 | Request latency `RequestMetrics TotalTimeMs` p99 for Produce/FetchConsumer | JMX | p99 Produce > 500 ms for 10m, warning | common rule of thumb, UNVERIFIED |
| 8 | `IsrShrinksPerSec` vs `IsrExpandsPerSec` | JMX | shrinks without matching expands for 10m, warning | UNVERIFIED |
| 9 | Disk free on log volume < 15 percent | node/cadvisor, N/A in compose | warning | not provable locally in compose |
| 10 | Exporter/broker `up == 0` | Prometheus | 2m, page | |

- Alert rules in `observability/alerts/kafka.rules.yml`, `promtool check rules`; unit tests in `kafka.rules.test.yml` with `promtool test rules` (synthetic series: fires at threshold, silent below, silent for a short blip, `for:` honoured). Same structure as `postgres.rules*.yml`.
- Backup/restore: Kafka is a log, not a backup target; state is rebuilt from RF=3. Document: MirrorMaker 2 or tiered storage for DR (not provable locally), KRaft metadata snapshot `__cluster_metadata` copy for controller-quorum loss, topic config is the code (section 6). RUNBOOK covers: ISR shrink, controller loss, disk full, consumer lag, SCRAM rotation, partition reassignment, rolling upgrade (`kafka-features.sh` finalize `metadata.version` last, because it is hard to downgrade).

## 5. Client best practices (per language)

Library per language:
- Go: **franz-go** v1.22.4 (pure Go, BSD-3, EOS, KIP-848). `segmentio/kafka-go` v0.4.51 is alive but lacks full transactions: not chosen. `kgo.Client` options: `kgo.RequiredAcks(kgo.AllISRAcks())`, `kgo.DisableAutoCommit()` for manual commit, `kgo.TransactionalID(...)` for EOS, `kgo.Balancers(kgo.CooperativeStickyBalancer())`, `kgo.ProduceRequestTimeout`, `kgo.RecordDeliveryTimeout`.
- Rust: **rust-rdkafka** v0.40.0 (librdkafka binding, EOS supported through librdkafka). Needs librdkafka build: use the `cmake-build` feature or `dynamic-linking` with a pinned system lib; document the supply-chain cost (C dependency). Alternative pure-Rust `rskafka` (UNVERIFIED maturity): not recommended for the template.
- Python: **confluent-kafka-python** v2.16.2 (librdkafka wheels, EOS, no GIL-bound consumer loop). Not `kafka-python` (UNVERIFIED current state).
- Node: **@confluentinc/kafka-javascript** v1.11.1 (librdkafka-based, kafkajs-like API option). **KafkaJS is effectively unmaintained**: last release 2.2.4 on 2023-02-27, last push 2024-08-02, volunteers only. Do not select it for new code.

Rules (all languages, expressed as librdkafka property names, franz-go has equivalents):
- Producer: `acks=all`, `enable.idempotence=true`, bounded `delivery.timeout.ms` (e.g. 30000), `request.timeout.ms`, `linger.ms` small, `compression.type=zstd` or `lz4`, handle the delivery report (an unchecked produce is a lost message). Flush on shutdown with a deadline.
- Retries with backoff: rely on the client's internal retry (`retry.backoff.ms`, `retry.backoff.max.ms`) inside the delivery timeout; application-level retry only for non-retriable-then-fixable errors, with jittered exponential backoff. Never retry in a tight loop.
- Consumer: `enable.auto.commit=false`, commit offsets AFTER the handler succeeded (at-least-once), handler idempotent (dedupe key = topic/partition/offset or a business id stored in the same DB transaction as the side effect), `partition.assignment.strategy=cooperative-sticky` (franz-go `CooperativeStickyBalancer`; with KIP-848 `group.protocol=consumer` is the next-gen alternative on 4.x, FETCHED that franz-go supports KIP-848), `session.timeout.ms`/`max.poll.interval.ms` sized to handler time, `group.instance.id` for static membership on stateful pods, `isolation.level=read_committed` when upstream is transactional.
- Poison messages: bounded in-process retries, then publish to `<topic>.dlq` with original headers plus error, partition, offset, attempt count, then commit. DLQ has its own retention, ACLs and a lag alert. Never block a partition forever on one record, and never drop silently.
- Exactly-once: Kafka-to-Kafka only through transactions (`transactional.id`, `sendOffsetsToTransaction`, consumer `read_committed`). Anything leaving Kafka (DB, HTTP) is at-least-once + idempotent handler (outbox pattern on the producing side to avoid dual writes).
- Lag: expose `records-lag` per partition (client metrics) and rely on kafka_exporter for group-level; shut down gracefully (`close()` leaves the group and commits).
- Connection: one long-lived client per process (pooling is internal); `client.id` set; `socket.connection.setup.timeout.ms`; TLS+SASL config from files; metadata refresh defaults kept.

## 6. Lint, format, static analysis, schemas

Topics as code: `kafka/topics/topics.yaml` (name, partitions, replication_factor, min_insync_replicas, retention_ms, retention_bytes, cleanup_policy, max_message_bytes, owner, producers[], consumers[], schema, dlq). One reconciler script (`kafka-topics-apply.sh`, uses `kafka-topics.sh --create --if-not-exists` and `kafka-configs.sh --alter`) applies it, and a checker (`kafka-topics-check.sh`, ran in the broker image or with plain bash+yq) validates statically:
- names match `^[a-z][a-z0-9._-]*$` and no `.`/`_` collision pair (Kafka metric names fold them);
- `replication_factor>=3` unless profile dev; `min_insync_replicas == RF-1` or 2; `unclean.leader.election.enable` not true; retention declared and bounded (no `-1` without an explicit `unbounded: true` + owner); partitions >= max consumers declared and power-of-two-free sanity (partition count never decreases: a diff against `HEAD` rejects reductions); every topic has an owner and a DLQ or an explicit `no_dlq` reason; ACL list is derived from `producers`/`consumers`, no ACL for a principal not in the spec.
- Live drift check (integration): `kafka-topics.sh --describe` and `kafka-configs.sh --describe` compared to the spec, nonzero on any difference (this is the "checked" half).
- Server config lint: `kafka-server-config-check.sh` greps `conf/*.properties` for: `allow.everyone.if.no.acl.found=false`, `authorizer.class.name` set, no `PLAINTEXT` listener outside dev override, `auto.create.topics.enable=false`, `unclean.leader.election.enable=false`, `super.users` has one entry, `min.insync.replicas>=2`, internal-topic RF>=3 in prod profile.
- `docker compose config -q` for compose validity; `hadolint` is not needed (no Dockerfile); shellcheck pinned for scripts (version: to be pinned); `yamllint` for YAML (to be pinned); `promtool check rules` and `promtool test rules` for alerts; `kafka-storage.sh format` smoke inside container for config sanity (Kafka validates configs at start).
- kcat: stale (1.7.0, 2021). Smoke tests use the in-image `kafka-console-producer.sh`/`kafka-console-consumer.sh` (produce, consume, ACL deny proof). Optional `kcl`/franz-go tool is UNVERIFIED.

Schemas (decision):
- A schema registry is NOT required for the template. Default: **Protobuf schemas in `kafka/schemas/*.proto`, checked by `buf lint` + `buf breaking` (against `origin/master`) + `buf format -d --exit-code`**, with the topic spec linking topic -> message type. Wire format: plain protobuf bytes, schema identity carried in a record header (`content-type`/`proto-message=...`) and a package version in the name (`foo.v1`). Breaking changes are blocked at CI, which is the compatibility check a registry would do at runtime.
- Registry stays optional: add a `compose.registry.yml` profile later (Confluent Schema Registry or Apicurio; images UNVERIFIED) for multi-team/Avro estates where producers are not all in one repo. Its trade-off: runtime compatibility enforcement and a dependency that can take down producers. Mark in the module README. Avro is not preferred (no buf-class tooling).

Formatters: `buf format` (protobuf), `shfmt` (shell, version to be pinned), `yamlfmt`/`yamllint` (to be pinned). Properties files have no formatter: the config check normalizes and sorts keys.

## 7. Testing strategy

| Tier | What | Hermetic in CI |
|---|---|---|
| Static | topics spec check, server config check, pin check, compose config, shellcheck, buf, promtool check | yes |
| Rule unit tests | `promtool test rules` | yes |
| Selftests with mutations | each check run against a mutated fixture must go RED | yes |
| Integration | real container (`apache/kafka:4.4.0` combined mode, SASL_SSL): create topics from spec, produce/consume, ACL deny, drift check, scrape both exporters and compare against `required-metrics.txt` | yes (docker in CI, like db-scrape-test.sh); under 2 min |
| Contract | `buf breaking` on schemas; topic spec vs consumer/producer declarations | yes |
| Failure injection | 3-broker + 3-controller profile: kill one broker, assert produce with acks=all continues and UnderReplicated fires; kill two, assert produce fails with NotEnoughReplicas and UnderMinIsr alert fires; assert no unclean election | yes but heavy (6 JVMs): run in a separate nightly/dispatch job, not the push gate (host-safety and 2-minute rule) |
| Client EOS | transactional produce then abort, `read_committed` consumer sees nothing | yes, in the service modules' tests |

## 8. Papers and standards

- Kafka 2011 paper: log + pull model; replication not in the paper, so set durability explicitly.
- KIP-500 / KIP-595 / KIP-853: KRaft; quorum of 3+; combined mode is dev only (FETCHED).
- KIP-98 / KIP-447 / KIP-890: idempotence and transactions; EOS limited to Kafka scope.
- Jepsen Redpanda 21.10.1 (2022): the Kafka-protocol analysis from 2022; it argues for failure-injection tests on acks and transactions. The Kafka-itself Jepsen is 2013 (0.8 beta, unclean election data loss), which is why `unclean.leader.election.enable=false` is non-negotiable.
- CIS Kafka benchmark: UNVERIFIED that a current official one exists; do not cite.
- NIST SP 800-52r2 (TLS 1.2+ ) for listener TLS (`ssl.enabled.protocols=TLSv1.3,TLSv1.2`, UNVERIFIED reference text).
- OWASP Docker Security Cheat Sheet for the container hardening list.

## 9. Proposed module layout (`prod-new/modules/broker-kafka/`)

Each file: gate, then the mutation that makes it RED.

```
module.json                                   gate: module-manifest check; mut: drop "kafka" language -> registry check RED
kafka/.env.example                            gate: env-example check lists every var compose uses; mut: remove a var -> RED
kafka/.gitignore                              gate: secrets-not-tracked check; mut: remove secrets/ line -> RED
kafka/README.md                               gate: doc-links check; mut: dead link -> RED
kafka/image.lock                              gate: kafka-pin-check.sh (digest form, same as compose); mut: tag-only ref -> RED
kafka/compose.yml                             gate: compose config -q + pin check + hardening grep (no PLAINTEXT, cap_drop, healthcheck, 127.0.0.1 binds); mut: add PLAINTEXT listener / unpinned image -> RED
kafka/compose.cluster.yml (3 ctrl + 3 broker) gate: cluster failure-injection test; mut: set min.insync.replicas=1 -> produce succeeds after 2 kills -> test RED
kafka/compose.observability.yml               gate: scrape test; mut: stop jmx agent -> required metrics missing -> RED
kafka/conf/server.dev.properties              gate: kafka-server-config-check.sh (dev allowed RF=1 only here); mut: allow.everyone.if.no.acl.found=true -> RED
kafka/conf/server.broker.properties           gate: same check, prod rules; mut: unclean.leader.election.enable=true -> RED
kafka/conf/server.controller.properties       gate: same; mut: process.roles=broker,controller in prod file -> RED
kafka/conf/jmx-exporter.yml                   gate: parity-check.sh vs required-metrics.txt; mut: delete UnderReplicated rule -> RED
kafka/tls/tls-init.sh                         gate: bootstrap test (certs, SAN, TLS1.2+); mut: SHA1/1024-bit key -> RED
kafka/bootstrap/10-scram.sh                   gate: bootstrap test (admin works, anonymous refused); mut: skip SCRAM -> anonymous accepted -> RED
kafka/bootstrap/20-acls.sh (from topics.yaml) gate: ACL deny test (unlisted principal gets TopicAuthorizationException); mut: add --allow-principal User:* -> RED
kafka/secrets/*.example, secrets/.gitignore  gate: secrets-as-files check (no password in env/compose); mut: inline password in compose -> RED
kafka/topics/topics.yaml                      gate: kafka-topics-check.sh + drift test; mut: RF=1 for a prod topic / partition reduction -> RED
kafka/topics/apply.sh                         gate: integration (apply twice is idempotent, drift = 0); mut: drop --if-not-exists / ignore retention -> drift RED
kafka/schemas/*.proto + buf.yaml              gate: buf lint, buf breaking, buf format; mut: remove a field number / rename -> RED
kafka/observability/alerts/kafka.rules.yml    gate: promtool check rules; mut: bad expr -> RED
kafka/observability/alerts/kafka.rules.test.yml  gate: promtool test rules; mut: raise threshold so alert never fires -> test RED
kafka/observability/required-metrics.txt      gate: parity-check.sh (live scrape contains each); mut: add a fake name -> RED
kafka/observability/exporter/kafka-exporter.env  gate: pin + least-privilege check; mut: use admin principal -> RED
kafka/observability/image.lock                gate: pin check; mut: unpin -> RED
kafka/observability/RUNBOOK.md                gate: every alert has a runbook anchor (alert-runbook check); mut: delete an anchor -> RED
scripts/kafka-pin-check.sh, kafka-pin-verify-live.sh   gate: their selftests; mut: break digest -> RED
scripts/kafka-config-check.sh                 gate: selftest with mutated fixtures (the listed mutations above)
scripts/kafka-topics-check.sh                 gate: selftest
scripts/kafka-bootstrap-test.sh               gate: CI integration job; mut: see bootstrap files
scripts/kafka-scrape-test.sh                  gate: CI integration job
scripts/kafka-ci-wired.sh                     gate: asserts the Makefile/CI invoke every check above; mut: remove a call -> RED (this is the "if the gate could not run at all" probe)
scripts/tests/*-selftest.sh                   gate: run in check-fast; each mutates the thing it guards and requires RED
```

Template wiring: unit kind `broker`, language `kafka`, path `kafka`; `make check-fast` = static + promtool + selftests (under 1 min, content-cached); `make verify` adds the single-node integration run; failure injection is a separate target.

## 10. NOT provable locally

- Real multi-AZ behaviour, `broker.rack` placement, network partitions across zones, real disk-full and slow-disk behaviour.
- Throughput/latency SLOs and capacity (needs production-like hardware); the p99 latency threshold is a placeholder.
- Managed Kafka (MSK, Confluent Cloud) IAM/auth: those use different auth mechanisms (IAM, API keys).
- Disk-free and node-level alerts need node_exporter/cAdvisor in a real cluster.
- DR (MirrorMaker 2, tiered storage), cross-region replication, backup of KRaft metadata under real quorum loss at scale.
- Rolling upgrade/downgrade of `metadata.version` on live data.
- Real certificate issuance (public CA / cert-manager) and rotation under load.

## UNVERIFIED summary
- Exact EOL dates of 4.x lines; image digest is Docker Hub tag-list value, not `imagetools inspect`; container uid; `--add-scram` syntax; bean names UnderReplicatedPartitions/OfflinePartitionsCount/IsrShrinks/RequestMetrics; `kafka_consumergroup_lag` name; all paper text (cited from memory); latency/ISR alert thresholds; Schema Registry/kcl/rskafka details; CIS Kafka benchmark existence.
