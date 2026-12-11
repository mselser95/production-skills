# Kafka unit (kind broker, language kafka)

Apache Kafka 4.4.0, KRaft only, pinned by digest in `image.lock`. Everything runs in containers; the host needs docker + make.

| Target | What |
|---|---|
| `make check-fast` | `scripts/kafka-check.sh` (pins, secure config, secrets, parity), topics-as-code check, `promtool check/test rules`, `buf lint` + `buf format`, `docker compose config -q`, shellcheck |
| `make test` | `scripts/tests/kafka-check-selftest.sh`: one mutation per rule, each RED with a green control |
| `make verify` | both of the above; what CI runs per unit, well under two minutes |
| `make live` | `scripts/kafka-live.sh` (real broker, SCRAM, ACLs, idempotent producer, exporters); minutes, run it by hand before a release or after a change to the broker config; never part of `verify` |

## Shape
- **Dev** (`compose.yml`): ONE combined node. SASL_SSL + SCRAM-SHA-512 on the client port, mTLS on the controller and inter-broker
  listeners, `StandardAuthorizer` with `allow.everyone.if.no.acl.found=false`, `auto.create.topics.enable=false`, unclean election off.
  First start: `bootstrap/init.sh` (secrets, dev CA, jmx jar by sha256), then `scripts/kafka-up.sh`. Add `127.0.0.1 kafka` to /etc/hosts for host clients.
- **Prod reference** (DOCUMENTED, statically checked, NOT run locally: 6 JVMs): 3 dedicated controllers (`conf/server.controller.properties`) + 3 brokers
  (`conf/server.broker.properties`, `broker.rack` per node), RF 3, min ISR 2, internal topics RF 3. Combined mode is dev only (Kafka docs).
  Certificates come from your own CA, not `init.sh`. No compose file ships for it on purpose.
- **Topics as code**: `topics/topics.yaml` is the only way a topic exists. `scripts/kafka_topics.py check` (RF>=3, 2<=min ISR<RF, retention, cleanup policy,
  DLQ or a reason, schema exists, principals `svc-*`, partitions never decrease with `--base`), `bootstrap/apply.sh` converges topics, configs and ACLs
  (derived from `producers`/`consumers`), `bootstrap/apply.sh drift` compares the live cluster with the spec.
- **Schemas**: protobuf in `schemas/`, `buf lint`, `buf format`, `buf breaking --against <baseline>` (CI against the default branch). No registry: add one only when
  producers live in several repos (it adds runtime compatibility checks and a dependency that can stop producers).
- **Observability**: jmx_exporter javaagent (allowlist, port 9404) + kafka_exporter (group lag, 9308), `required-metrics.txt`, alerts + promtool tests, `RUNBOOK.md`.

## Secrets are 0600
`bootstrap/init.sh` writes secrets, the dev CA key and the keystores with `umask 077` (files 0600, dirs 0700), readable only by the uid that ran it. The broker container runs as
`${KAFKA_UID:-1000}:${KAFKA_GID:-1000}`: on Linux export `KAFKA_UID=$(id -u) KAFKA_GID=$(id -g)` for BOTH init.sh (run it with `--user` of that uid) and compose. Dev broker data is a tmpfs owned by that uid.

## Clients (rules for services)
Go franz-go, Python confluent-kafka, Rust rust-rdkafka, Node @confluentinc/kafka-javascript (KafkaJS is unmaintained since 2023). Producer: `acks=all`,
`enable.idempotence=true`, bounded `delivery.timeout.ms`, check every delivery report. Consumer: `enable.auto.commit=false`, commit after the handler succeeded,
idempotent handlers, cooperative-sticky, poison messages go to the topic's DLQ after bounded retries. Exactly-once is Kafka-to-Kafka only (transactions +
`read_committed`); anything leaving Kafka is at-least-once with an idempotent handler.

## Notes
- kafka_exporter v1.11.0 has no password-file flag ([flags](https://github.com/danielqsj/kafka_exporter#flags)). Its CLI library expands an `@file` argument itself ([kingpin v2.4.0 parser.go](https://github.com/alecthomas/kingpin/blob/v2.4.0/parser.go)), so `scripts/kafka-up.sh` writes `secrets/kafka_exporter_args` (mode 0644 inside the 0700 git-ignored `secrets/`: the exporter runs as another uid) and the compose command is `@/run/secrets/exporter_args`: the password is on no command line and in no environment (`ps`, `/proc/<pid>/environ`, `docker inspect`). kafka-live.sh creates SCRAM users with `kafka-configs.sh --add-config-file` fed from stdin, so no password is on an argv either. UNPROVEN in the image: a live run must show the exporter scrapes (`kafka_up 1`), `docker inspect` of the exporter shows no password, and the users created through the file authenticate (kafka-live.sh section 4).
- Jepsen has no 2022 Kafka analysis (the 2022 one is Redpanda; the Kafka one is 2013). Durability here rests on RF 3 + min ISR 2 + acks=all + no unclean election, enforced by the checks, not by that report.
- NOT provable here: multi-AZ placement, disk-full, DR (MirrorMaker 2, tiered storage), real CA rotation, rolling upgrade of `metadata.version`, throughput SLOs.
