# broker-sqs

SQS is managed, so this unit has two halves.

- **Local emulator** (ElasticMQ 1.7.1, pinned by digest in `image.lock`) for dev and CI. `compose.yml` binds
  127.0.0.1:9324 only, read-only rootfs, all caps dropped, non-root uid 10001. It enforces NO IAM, queue policy,
  SSE or redrive-allow policy: those are checked statically (policies/, parliament) and only real AWS proves them.
- **Queue definitions as code**: `queues.yaml` (schema `queues.schema.json`) renders `elasticmq.conf` and
  `terraform/queues.auto.tfvars.json` (the variable contract for infra-terraform, see `terraform/README.md`).
  `make gen` regenerates; `make check-fast` fails when a generated file is stale.

Every queue gets a DLQ of the same type with a redrive policy (max_receive_count) and a redrive-allow policy for
its source only. Long polling is 20 s everywhere. Consumers must be idempotent (at-least-once delivery): derive a key,
insert it in the same transaction as the side effect, delete the message after commit.

Gates: `make check-fast` (hermetic, no docker), `make verify` (promtool, YACE verify-config, jsonschema, parliament
offline, in pinned containers), `make test` (live round trip). Real IAM, SSE, SecureTransport enforcement, CloudWatch
emission and `terraform apply` are NOT provable locally. Alerts and runbook: `observability/`.

Points measured on 2026-12-04, see `../scripts/sqs-live.sh`: the ElasticMQ image defaults to root but runs as 10001 with a
read-only root and no capabilities. Generated config does not carry retention, SSE or redrive-allow (ElasticMQ has no setting for them).
Measured against ElasticMQ 1.7.1: FIFO dedup (repeated MessageDeduplicationId dropped) and per-group order work; redrive to the
DLQ after max_receive_count works; the `RedriveAllowPolicy` attribute is REJECTED by the emulator, so redrive-allow is only
declared for real SQS (terraform/README.md) and cannot be tested locally.
