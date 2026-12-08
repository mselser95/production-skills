# rabbitmq - RabbitMQ 4.4 work queue with a dead-letter queue

One hardened RabbitMQ broker (single node, for dev and CI), TLS on AMQP and on the management API, three
least-privilege users, a quorum work queue with a delivery limit and a dead-letter queue loaded as code at
boot, and the alerts that go with it. Image pins are in `image.lock` (RabbitMQ 4.4.1, by digest).
First pass: see "What is NOT proven" before relying on anything here for production.

```
bash bootstrap/gen-secrets.sh secrets     # once: dev CA + server cert, one password file per user, definitions.json with hashes (gitignored)
docker compose up -d                      # or `make up`, which also refuses a stale definitions.json
make check-fast   # hermetic: pins, compose hardening, conf, definitions, users, alerts, runbook, docs
make verify       # pinned containers: compose config, promtool check/test rules
RABBITMQ_LIVE_CLIENT_IMAGE=<image with python3> make test   # a real broker: TLS, least privilege, confirms, DLQ, alarm, scrape
```

## Queue or stream

This module ships a routed work queue: per-message ack, routing by exchange, redelivery, a dead-letter queue.
Use a quorum queue when each message is a unit of work that one consumer handles and acknowledges. Use a
stream (`x-queue-type: stream`) instead for many independent readers, replay, or a large backlog: it needs
its own `max-age` / `max-length-bytes` or it fills the disk, and it is NOT shipped here. For a partitioned
log use the broker-kafka module; for a managed queue, broker-sqs; for a lighter subject bus, broker-nats.

## Client contract

The broker cannot enforce what a client does. These are rules for every producer and consumer, and they are
**client-side**: nothing in this module checks your code.

- **Publisher confirms, always.** Enable confirm mode, publish with `delivery_mode=2` (persistent) and
  `mandatory=true`, and treat a message as sent only after the broker's ack. A `basic.return` before the
  ack means the exchange had no matching queue; a nack means the queue refused it (`reject-publish` when
  full). An unconfirmed message is not sent: retry it, or fail the caller.
- **Manual ack, always.** Consume with manual ack (never auto-ack) and a bounded prefetch (`basic_qos`); ack
  only after the work is durably done. Do not hold a delivery longer than `consumer_timeout`.
- **At-least-once means duplicates.** A confirmed publish retried after a timeout, or a delivery redelivered
  after a crash, arrives twice. Consumers must be idempotent (a dedup key in the message, checked in the
  same transaction as the side effect). When the message must be sent exactly when a database row commits,
  use a transactional outbox: write the row and the outbox record in one transaction, and let a relay
  publish with confirms.
- **Poison messages.** a `basic.reject` with requeue makes the broker redeliver; the live drill proves exactly this path: reject, redelivery, and after 5 redeliveries (6 deliveries in all)
  the broker moves the message to `orders.dead` (the dead-letter queue) with `x-first-death-reason:
  delivery_limit`. A person inspects it; nothing requeues it automatically.

## Settings

Every non-default in `conf/rabbitmq.conf`, with the reason. Values marked (judgement) are this module's own
choice, not a vendor number. `make check-fast` pins each of them (exact value, or a range with a derived
rule) and the live lane reads the effective value back where it can.

| Key | Value | Why |
|---|---|---|
| `default_queue_type` | `quorum` | the default for new queues is classic, which is not replicated and has no delivery limit (a quorum queue is replicated, but on this single node it tolerates ZERO node failures); the vhost also carries `default_queue_type: quorum` |
| `listeners.tcp` | `none` | there is NO plaintext AMQP listener; the live lane proves 5672 refuses and a plaintext header on the TLS port gets no handshake |
| `listeners.ssl.default` | `5671` | AMQP over TLS, published on 127.0.0.1 only |
| `ssl_options.cacertfile` / `ssl_options.certfile` / `ssl_options.keyfile` | `/run/secrets/...` | certificate material is mounted read-only from `secrets/`, never in the tree or in env |
| `ssl_options.verify` | `verify_none` | server-side TLS only: clients authenticate with a user and password, not a certificate. Mutual TLS is a production option, not shipped |
| `ssl_options.fail_if_no_peer_cert` | `false` | follows from `verify_none` |
| `ssl_options.versions.1` / `ssl_options.versions.2` | `tlsv1.3` / `tlsv1.2` | no older protocol is offered |
| `management.ssl.port` | `15671` | the management API and UI exist (administration, the least-privilege proof) and are TLS-only: there is no `management.tcp` listener |
| `management.ssl.cacertfile` / `management.ssl.certfile` / `management.ssl.keyfile` | `/run/secrets/...` | same certificate files as AMQP |
| `prometheus.tcp.port` | `15692` | the `rabbitmq_prometheus` plugin; plaintext and UNPUBLISHED: scrape it from the compose network. It has no authentication: never publish it |
| `definitions.import_backend` | `local_filesystem` | topology as code, loaded at boot |
| `definitions.local.path` | `/run/secrets/definitions.json` | the rendered file (it holds password hashes, so it is a secret, 0600) |
| `definitions.skip_if_unchanged` | `true` | skip the import when the file did not change; an import never deletes objects, so drift is something to check, not something the broker repairs |
| `vm_memory_high_watermark.absolute` | `768MiB` | below the container `mem_limit` of 1g: the default is 60% of the RAM the broker detects, which in a container can be the host's. At the watermark the memory alarm blocks every publisher |
| `disk_free_limit.absolute` | `1GB` | at least the memory watermark (RabbitMQ guidance); the default 50 MB is too low for the quorum WAL. Free space below it raises the disk alarm and blocks every publisher |
| `consumer_timeout` | `600000` | 10 minutes (judgement; the default is 30). A consumer that holds a delivery longer has its channel closed and the message redelivered. It must exceed your slowest handler |
| `max_message_size` | `1048576` | 1 MiB (judgement); bounds a hostile or buggy publisher (the default is 16 MiB) |
| `max_channels_per_connection` | `128` | judgement; bounds channel leaks per connection (this is the current key name; the 4.4.1 broker logged `channel_max was renamed to max_channels_per_connection` when the old name was set; whether the old name is still honoured was not verified) |
| `heartbeat` | `30` | seconds; dead peers are detected in about a minute |

Not set on purpose: `loopback_users` (the `guest` user does not exist: definitions replace the default user),
`default_user` / `default_pass` (plaintext credentials in config), any `cluster_formation` or
`cluster_partition_handling` key (single node), `quorum_queue.*` and WAL sizes (defaults).

## Topology and users (definitions/definitions.json)

- vhost `app` (not `/`), default queue type quorum.
- exchange `orders.ex` (direct) -> queue `orders.work` (quorum) by key `orders.created`.
- policy `orders-work`: `delivery-limit` 5, `max-length` 10000, `max-length-bytes` 100 MiB, `overflow:
  reject-publish`, `dead-letter-exchange: orders.dlx`, `dead-letter-strategy: at-least-once`. `reject-publish`
  is required by at-least-once dead-lettering; `drop-head` would silently fall back to at-most-once.
- exchange `orders.dlx` -> queue `orders.dead` (quorum, bounded, no further dead-lettering). With at-least-once
  dead-lettering a dead letter stays in the SOURCE queue until `orders.dead` has confirmed it: a full or unconsumed
  `orders.dead` therefore keeps messages in `orders.work`, counting against its limits and able to block it. Drain or
  redrive `orders.dead` (RUNBOOK: `RabbitDeadLetters`, `RabbitReadyBacklogGrowing`).
- users: `admin` (tag `administrator`; full rights on `app`; bootstrap and inspection), `app` (no tags; configure
  `^$`, write `^orders\.ex$`, read `^orders\.work$`: it can publish and consume, never declare, never touch the
  DLX or DLQ, never use the management API), `monitor` (tag `monitoring`, no queue rights).
- Passwords are random, written to files by `bootstrap/gen-secrets.sh` (0600); only their SHA-256 hashes enter
  `secrets/definitions.json`; the tree holds `@HASH:<user>@` placeholders.

## What is proven

Proven on RabbitMQ 4.4.1-alpine (see `image.lock`) by `make test` (`scripts/rabbitmq-live.sh`), 2026-12-07, one broker:

- TLS is enforced: no listener on 5672; a plaintext AMQP header on the TLS port gets no handshake.
- `guest` and a wrong password are refused; `guest` does not exist; the only vhost is `app`.
- The app user cannot declare queues, cannot write to `orders.dlx`, cannot publish through the default exchange to `orders.dead` or `orders.work` (it has no write right on `amq.default`), cannot read `orders.dead` (all 403) and
  cannot use the management API (401); `monitor` and `admin` can read it; the app user cannot delete a queue.
- Publisher confirms: messages are confirmed after enqueue; a mandatory publish to an unbound key is returned
  before its ack.
- A poison message (rejected with requeue on every delivery) is delivered 6 times (the first plus 5
  redeliveries, observed) and then sits in `orders.dead` with `x-first-death-reason: delivery_limit`.
- Three confirmed messages survived `docker kill` (SIGKILL) of the broker process on the quorum queue: that proves log replay after a process crash on one node, nothing about power loss, disk loss or node loss (a single node tolerates none).
- A memory alarm blocks a publisher (`connection.blocked`, no confirm) and the confirm arrives after it clears.
- Effective `consumer_timeout`, memory limit and disk limit equal the config; every name in
  `observability/required-metrics.txt` is served by the two Prometheus endpoints; port 15692 is not published.
- The alert rules pass `promtool test rules` (a firing and a quiet case each, plus two-broker aggregation cases).

## What is NOT proven

- Anything multi-node: partitions, majority loss, leader failover, Khepri/Raft behaviour, the 3-node profile.
- Power loss: SIGKILL keeps the page cache. fsync semantics of the quorum WAL under power loss are not tested.
- Delivery limit under the other paths, NOT drilled: `basic.nack`, a consumer crash or disconnect, `consumer_timeout`. Newer RabbitMQ versions count failed deliveries differently from plain requeues, so do not assume they behave like the drilled reject. Priorities are not drilled either.
- The disk alarm, `max-length` overflow (`reject-publish` nack) and consumer-timeout drills are written in the
  README and runbook only; the live lane runs the memory alarm, not these.
- TLS PKI: the dev CA is throwaway (30 days). Production certificates, rotation, mutual TLS and cipher policy
  are yours. Throughput, latency and AZ failure are not measured.
- Alert thresholds are starting points. The rules were run by `promtool` against synthetic series and their
  metric names against a live scrape, but never against a loaded production broker.
- `scripts/rabbitmq-live.sh` takes its client image from the operator (`RABBITMQ_LIVE_CLIENT_IMAGE`): there is no
  pinned client image yet, and the client is a small stdlib probe, not a library.
- The management and Prometheus plugins ship in the official image; their licences and the image's bundled
  software were not reviewed for this README. RabbitMQ itself is MPL 2.0 (not re-verified).

## Alerts

`observability/alerts/rabbitmq.rules.yml`: ten rules, each with a firing and a quiet promtool case and a
RUNBOOK section. Two scrape jobs feed them: `rabbitmq` = `/metrics`, `rabbitmq-detailed` =
`/metrics/detailed?family=queue_coarse_metrics` (the per-queue series). Aggregations keep `job`, so several
clusters in one Prometheus are never pooled.

See also (architecture cards): log-vs-queue-messaging, transport-and-rpc-choice.
