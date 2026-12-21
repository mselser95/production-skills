# Brief: prod-new/modules/broker-rabbitmq (written 2026-12-07, read-only recon)

Mirror `broker-nats` (origin/master, reg. commit a9f596fa, last fix c35bf413). Kafka has the richer
topology lock (`topics.lock`) and a python conf gate; NATS is the closer shape (single node, bcrypt auth,
streams-as-code, one `*-check.sh` + one `*-selftest.sh` mutation suite, separate `*-live.sh`).

## 1. Pinned version, image, licence
- Series: 4.4 (4.4.1, 2026-11-16, community support to 2027-07-31), 4.3 (4.3.8, community ends 2027-01-31, too close),
  4.2/4.1/4.0 out of community support. PIN 4.4.1: age 21 days at 2026-12-07 (>= the 7-day module rule), GitHub release, not a pre-release.
- Image: official Docker Hub `rabbitmq`. Candidate lock (index digests read from the registry API on 2026-12-07, NOT via docker):
  - `server.image = rabbitmq`, `server.tag = 4.4.1-alpine`, `server.digest = sha256:c71e1fed771e837b535e8dc6f54f09b6048190b71e85003d02afc07e6542f0df`
  - `4.4.1-management-alpine` = `sha256:74a59d9520d8b80f11871ba942e8a63645050b6500b5b74c22475c91ac4ad089` (only if the live lane needs the HTTP API).
  - Implementer MUST re-run `docker buildx imagetools inspect` (owner/CI side) to add `.linux/amd64`/`.linux/arm64` per-arch digests like nats `image.lock`.
- `image.lock` keys copied from nats: `verified_utc`, `server.release_utc`, `server.version`, `server.tag`, `server.digest`, `prometheus.*` (promtool, same pin as nats: v3.16.0 sha256:9332...73cd). Add `cli.*` only if a client image is chosen (Q3).
- Licence: RabbitMQ server is MPL 2.0 (from memory; the Docker Hub page only links to the licence and says the image bundles other software with other licences). Verify at https://www.rabbitmq.com/docs/... licence page before README claims it. Broadcom owns it; commercial support is separate.
- No exporter image needed: the `rabbitmq_prometheus` plugin ships in the server image (port 15692).
- Metadata store: from 4.3 Khepri (Raft) is the only metadata store; Mnesia gone. Consequence: metadata writes need a majority. 4.0/4.2 defaults and the feature-flag path NOT verified; irrelevant on a 4.4 pin.

## 2. Module layout (mirror of broker-nats)
```
prod-new/modules/broker-rabbitmq/
  module.json                       # id broker-rabbitmq, unit_kind broker, units[{id rabbitmq,kind broker,language rabbitmq,path rabbitmq}], placement rabbitmq/** + scripts/** -> root
  rabbitmq/
    Makefile                        # check-fast (hermetic), verify (pinned containers), test (live), up; `verify:` must NOT list check-fast (nats pattern) unless you also edit matrix, see s6
    README.md  .env.example  .gitignore  image.lock
    compose.yml  compose.observability.yml
    conf/rabbitmq.conf  conf/enabled_plugins          # enabled_plugins: [rabbitmq_prometheus].  (no management, no stomp/mqtt/web)
    definitions/definitions.json                      # vhosts, users (hashed), permissions, exchanges, queues, bindings, policies
    secrets/.gitignore  secrets/definitions.example.json   # generated, byte-compared render (nats auth.example.conf pattern)
    bootstrap/gen-definitions.sh                      # renders secrets/ from definitions.json + generated passwords; umask 077, chmod 600/700
    observability/{RUNBOOK.md,required-metrics.txt}  observability/alerts/{rabbitmq.rules.yml,rabbitmq.rules.test.yml}
  scripts/
    rabbitmq-check.sh               # hermetic gate; prints `RED <rule>: <why>` and final `rabbitmq-check: FAIL <n>`
    rabbitmq_conf.py                # strict parser for rabbitmq.conf + definitions schema (cf. kafka_conf.py / nats-gen-conf.py); run `python3 -I`
    rabbitmq-verify.sh              # docker: compose config -q, `rabbitmq-diagnostics check_config`? (see not-verified), promtool check/test rules
    rabbitmq-live.sh                # live lane, containers named pskl-rabbitmq-live-*
    tests/rabbitmq-selftest.sh      # control + one mutation per rule (nats `case_` harness)
```

## 3. Shipped topology and config, reason per non-default
`conf/rabbitmq.conf` (new-style sysctl format; every key once, strict parser, same smuggling mutations as nats: `;`, `,`, inline `#`, CR, duplicates):
| Setting | Value | Why (source) |
|---|---|---|
| `loopback_users.guest` | NOT set to none; guest deleted by definitions | guest/guest works only on loopback by default (access-control doc); the image creates it with the management plugin on, so definitions must define real users and the gate forbids `guest` |
| `default_user`/`default_pass` | absent | only apply on first boot; plaintext creds in conf. Use definitions with `password_hash` |
| `definitions.import_backend = local_filesystem`, `definitions.local.path = /etc/rabbitmq/definitions.json`, `definitions.skip_if_unchanged = true` | | declaration as code; import runs at boot after plugins; file never overwrites existing broker objects, so drift is a live-lane check, not a promise |
| `vm_memory_high_watermark.absolute` | e.g. `768MiB` with container `mem_limit: 1g` | default is 60% of detected RAM and a container cgroup may not be seen; absolute is the doc's container advice. Alarm blocks ALL publishing connections; it is a throttle not a cap, so keep headroom |
| `disk_free_limit.absolute` | >= RAM (doc: set equal to memory) | default 50 MB is too low; alarm blocks producers cluster-wide |
| `consumer_timeout` | `1800000` explicit (the 30 min default) or lower, e.g. 600000 | explicit so it is reviewable; on expiry AMQP 0-9-1 consumers are cancelled or the channel closed with PRECONDITION_FAILED. Gate: must be set, must exceed the worker's max handling time documented in README |
| `listeners.tcp.default` | `127.0.0.1`-published port only in compose; `listeners.ssl.default` + `ssl_options.verify = verify_peer`, `fail_if_no_peer_cert = true` in prod profile | TLS documented as production profile; dev ships plain on loopback (like nats). Cert material never in tree |
| `prometheus.tcp.port = 15692` bound loopback in compose | | exporter in same netns pattern as nats (`network_mode: service:`) or Prometheus on an internal network; never published |
| `channel_max`, `max_message_size = 1048576`, `heartbeat`, `tcp_listen_options` | explicit | bound hostile/buggy clients (nats `max_payload`, `max_connections`). Doc says nothing on `channel_max` in the production checklist: value is a judgement, mark as such |
| `collect_statistics_interval`, `management.*` | omitted | management plugin not enabled in shipped config |
| `cluster_formation.*`, `cluster_partition_handling` | commented profile only | single node shipped; doc profile: 3 members (odd, majority for Raft/Khepri/quorum), `pause_minority` when unsure |
| `quorum_queue.*`/`raft.wal_max_size_bytes` | defaults | WAL default 512 MB; node needs 3-4x free; do not tune in a template |
- Compose hardening copied from nats: pinned `image: rabbitmq:4.4.1-alpine@sha256:...` equal to image.lock, `user:` non-root (image's `rabbitmq` uid 999; verify in live lane, Docker Hub page does not state it), `read_only: true` + tmpfs `/tmp` + named volume `/var/lib/rabbitmq`, `cap_drop: [ALL]`, `no-new-privileges`, `pids_limit`, `cpus`, `mem_limit`, ports `127.0.0.1:`. Erlang cookie: file in volume, never in tree.
- `definitions.json` topology (the template's worked example, mirror of ORDERS/DLQ):
  - vhost `/app` (not the default `/`), users `admin` (tags `administrator`, only configure on `^$`? no: full on /app for bootstrap), `producer` (write `^orders\.ex$` only, configure `^$`, read `^$`), `worker` (read `^orders\.work$` only, write `^$`... but needs write to the DLX? NO: dead-lettering is done by the broker, not the user). Passwords bcrypt/SHA-256 `password_hash` + `hashing_algorithm` (field name NOT verified in the doc page; check an export) and generated into `secrets/`.
  - exchange `orders.ex` (direct, durable); DLX `orders.dlx` (fanout/direct, durable).
  - queue `orders.work`: `x-queue-type: quorum`, `durable: true`, `x-delivery-limit` finite (default 20 since 4.0: set 5 explicitly, never -1), `x-dead-letter-exchange: orders.dlx`, `x-dead-letter-strategy: at-least-once`, `x-overflow: reject-publish` (REQUIRED by at-least-once; drop-head silently falls back to at-most-once; reject-publish-dlx unsupported on quorum), `x-max-length` and `x-max-length-bytes` set (unbounded queue = memory/disk alarm), optional `x-message-ttl`. At-least-once DLX also needs the `stream_queue` feature flag (on by default in 4.x; not verified).
  - queue `orders.dead` (quorum, bounded, no DLX) bound to `orders.dlx`.
  - Prefer POLICIES over queue arguments for tunables (delivery-limit, max-length, overflow, DLX): changeable without redeclare. Operator policies (admin-owned caps that users' policies cannot exceed) are NOT covered by the definitions page I read: verify before using; default = plain policies.
  - Priorities: 4.3+ quorum queues have 32 strict levels with no `x-max-priority`; before 4.3 two buckets. Single-active-consumer is supported on quorum (`x-single-active-consumer`); exclusive consumers are not. Ship neither by default; document.
  - Stream (`x-queue-type: stream`) NOT shipped: use when many independent readers, replay, big backlog; must set `max-age`/`max-length-bytes` or it fills the disk; offset tracking and producer-name dedup are client-library features (stream port not verified). Document in README "queue or stream", one JSON example in `definitions/examples/` kept out of the import path.
- Forbidden (gate): classic queue type or no `x-queue-type` (defaults to classic unless `default_queue_type` set: set `default_queue_type = quorum` in conf and gate it), `ha-mode`/`ha-params` policies (classic mirroring removed in 4.0), non-durable queues/exchanges in the shipped topology, auto-delete, exclusive, `guest` user, `loopback_users none`, queue without length/bytes limit and without finite delivery limit.

## 4. Hermetic gates (all in `rabbitmq-check.sh`; one python process, no docker, seconds) and the mutation each needs
Each row = one `case_` in `rabbitmq-selftest.sh`: control green, mutate ONE file, assert file changed, assert `RED <rule>` text.
| Gate | Proves | Mutation -> RED |
|---|---|---|
| pins | tag != latest, digest `sha256:[0-9a-f]{64}`, `server.version` == tag prefix, release age >= 7d at `verified_utc` | tag `latest`; digest `sha256:abc`; `release_utc` 2026-12-01 |
| compose-lock | compose image ref == image.lock ref | change tag in compose only |
| hardening | user, read_only, cap_drop, no-new-privileges, loopback port | delete `user:`; `read_only: false`; publish `5672:5672`; publish 15692 |
| conf-strict | every conf line canonical, no dup keys, no `;`/`,`/inline-comment/CR | dup `vm_memory_high_watermark`; `max_message_size = 0`; `;` smuggle |
| conf-required | watermark absolute, disk_free_limit, consumer_timeout, default_queue_type=quorum, import backend, skip_if_unchanged | delete each line (one case each) |
| conf-forbidden | `loopback_users.guest = false`, `default_user`/`default_pass`, `listeners.tcp` on 0.0.0.0, mnesia/classic-mirroring keys | append each |
| definitions-schema | JSON parses, no duplicate keys, only known top-level keys, every queue `x-queue-type=quorum` | change to `classic`; add `"ha-mode"` policy; unknown key |
| definitions-dlq | every work queue has DLX + at-least-once + reject-publish + finite delivery-limit + max-length; DLX exchange exists and has a bound dead queue | drop `x-dead-letter-strategy`; overflow `drop-head`; delivery-limit -1; remove dead queue binding |
| definitions-auth | no `guest`; users have `password_hash` (not plaintext), permissions on a named vhost not `/`, no `.*` write/configure for non-admin, worker cannot write to exchanges | add guest; plaintext `password`; `"write": ".*"` for worker |
| secrets | `secrets/` holds only generated example + .gitignore; no PEM/Erlang cookie; `definitions.example.json` byte-equals the generator render | touch stray file; hand-edit example; cookie in tree |
| alert-metric | every metric in a rule is in `required-metrics.txt` | rename metric in rule |
| alert-tested | every `alert:` has a promtool case (parsed, not grepped) | rename alertname in test |
| alert-runbook | every alert has a `## <Name>` in RUNBOOK.md | rename heading |
| docs | README contains the sections: queue vs stream, at-least-once (duplicates possible), idempotent consumer + outbox, consumer_timeout, flow control/alarms, NOT provable locally | `sed` out a phrase |
| consumer-examples | any shipped client snippet in README/examples: no `auto_ack=True` / `autoAck: true` / `no_ack`, uses confirms + `mandatory`, sets prefetch | add `auto_ack=True` to README example; remove `basic_qos` |
| make | Makefile has check-fast/verify/test/up; `up` renders fresh secrets | rename `verify:` |
- Alert rules (starting points, state "not from an official document"): `RabbitDown` (`up==0`), `RabbitMemoryAlarm`, `RabbitDiskAlarm`, `RabbitFdHigh` (open/max > 0.8), `RabbitReadyBacklogGrowing` (ready > N and deriv > 0), `RabbitUnackedHigh`/stuck consumers (unacked high with ack rate 0), `RabbitRedeliveries` (increase of redelivered), `RabbitDeadLetters` (`orders.dead` depth > 0), `RabbitPublishConfirmGap` (published - confirmed sustained), `RabbitRaftElections` (election churn in quorum queues), `RabbitConnectionChurn`. One promtool firing case each + one healthy group that stays silent (nats test file pattern).
- Metric names for `required-metrics.txt` MUST come from a real scrape in the live lane (nats rule). Doc-confirmed on `/metrics/detailed`: `rabbitmq_detailed_queue_messages_ready|unacked`, `..._queue_messages_redelivered_total`, `..._exchange_messages_published_total|confirmed_total`, `..._process_open_fds|max_fds`, `..._raft_*`. The aggregated `/metrics` names (`rabbitmq_queue_messages_ready`, `rabbitmq_alarms_memory_used_watermark`, `rabbitmq_alarms_free_disk_space_watermark`, `rabbitmq_alarms_file_descriptor_limit`, `rabbitmq_channel_messages_*`) are from my memory, NOT verified. Per-queue series need `/metrics/per-object` or `detailed?family=`: decide which endpoint the rules use (aggregated is constant-size; per-object does not scale).

## 5. Live lane (separate; Docker, never in hermetic gate or selftest; owner or CI-container run)
`rabbitmq-live.sh` (pskl-rabbitmq-live-* containers only; shorten delivery/consumer timers like nats shortens backoff). Proves on a real broker:
1. anonymous/guest/wrong-password refused; `guest` absent from `list_users`; ports not reachable beyond loopback.
2. definitions imported; re-import (restart) is idempotent; effective values via `rabbitmqctl environment` / `rabbitmq-diagnostics` equal shipped conf (watermark, disk limit, consumer_timeout, default queue type).
3. publisher confirms: confirm after enqueue on quorum queue; `mandatory` publish to unbound key returns `basic.return` before ack.
4. poison message: reject (not nack: on 4.3+ doc pages disagree, see s10) until delivery-limit, message lands in `orders.dead` with `x-first-death-*` headers; asserted on server state, bounded loop, no fixed sleeps.
5. overflow: fill to max-length, publisher gets nack (reject-publish) not silent drop.
6. memory alarm: set tiny watermark (`rabbitmqctl set_vm_memory_high_watermark`), publisher sees blocked connection, recovers after clearing. Disk alarm likewise (`set_disk_free_limit`).
7. consumer_timeout shortened: unacked delivery is requeued and consumer cancelled/channel closed.
8. scrape of `:15692/metrics` contains every name in `required-metrics.txt`; promtool rules pass against a real scrape snapshot.
9. permissions: producer cannot read, worker cannot publish (refusal is `ACCESS_REFUSED`).
10. restart with persistent volume: durable messages survive; data-loss behaviour at power loss NOT provable locally.
Client for 3,4,5: pinned python+pika image or `rabbitmqadmin-ng`/`amqp-publish` image; needs `cli.*` lock entry (Q3).
README "NOT provable locally": multi-node partitions, majority loss, Raft/WAL under fsync loss, TLS PKI, throughput, AZ failure.

## 6. Registration checklist (each table; parity selftest goes RED both ways)
Language token = `rabbitmq`, kind `broker`, path `rabbitmq`. Files (from nats's footprint on master):
1. `scripts/assemble.py:265` FIXED_PATHS `("broker","rabbitmq"): "rabbitmq"` (+ UNIT_DIRS entry; locate with `rg -n '"kafka"' scripts/assemble.py`).
2. `prod-new/modules/monorepo-root/scripts/monorepo_check.py:38,45` KINDS broker tuple and FIXED_PATHS.
3. `.../monorepo-root/scripts/monorepo-ci-matrix.py` (`VERIFY_RUNS_CHECK_FAST`: language listed iff unit Makefile `verify:` lists `check-fast`; nats deliberately omitted).
4. `.../monorepo-root/.github/workflows/monorepo-ci.yml`: unit-path regex (line ~111, fixed paths alternation), error message line ~112, `docker version` toolchain step (like line 215 for nats, `if: matrix.language == 'rabbitmq'`), `case "$LANGUAGE"` arm (line ~258).
5. `.../monorepo-root/docs/repo-schema.md` lines 24, 44; `.../monorepo-root/README.md:250` table row.
6. `scripts/tests/registration-parity-selftest.sh:354-365` (regex strings are mutated verbatim: update the literal alternations) .
7. `scripts/tests/monorepo-root-ci-selftest.sh`: **TRAP** lines 1331, 1358, 2280, 2300 use `rabbitmq` as the "unknown broker language must be refused" example and mutate the tuple `("kafka","nats","sqs")`. Registering rabbitmq breaks these: switch the unknown example to another name (e.g. `activemq`) and extend the tuple literals at 2269/2280/2296 and the `NKU`/language tables at ~1300-1352 and 1315, 1337 (pathok list).
8. `scripts/tests/lib/assembled-unit.sh:15,46,257,267` and `scripts/tests/assembled-unit-broker-cache-selftest.sh:12-13`: add a `broker-rabbitmq` row (assembled-repo run of shipped `make check-fast`), `au_siblings` if it owns root `scripts/` files.
9. `scripts/tests/module-rules-test-selftest.sh:186` module list.
10. `_shared/probes/probe-wiring.sh:197-199`: three entries for `rabbitmq-check.sh`, `rabbitmq-live.sh`, `rabbitmq-verify.sh` with the reason strings (same text pattern).
11. `benchmarks/selftest-weights.tsv:102` and `benchmarks/suite-inputs.tsv:94` rows for `rabbitmq-selftest.sh` (weight 5 like nats); `benchmarks/mutation-baseline.md` if the registration commit touched it.
12. Cards: s8. Finish with `bash scripts/verify-standard.sh` ending `FAIL 0` (not run by me).

## 7. Task slices (each <= ~40 calls, disjoint files; dispatch implementer Sonnet, validator after)
- T1 skeleton + pins: `module.json`, `image.lock`, `compose*.yml`, `Makefile`, `.env.example`, `.gitignore`, pin/compose/hardening part of `rabbitmq-check.sh` + its selftest cases. (Owner needs per-arch digests, Q2.)
- T2 conf + gate: `conf/*`, strict parser in `rabbitmq_conf.py`, conf-strict/required/forbidden rules + selftest cases.
- T3 topology: `definitions/`, `bootstrap/gen-definitions.sh`, `secrets/*`, definitions-schema/dlq/auth/secrets rules + cases (largest; split schema vs auth if needed).
- T4 observability: alert rules, promtool tests, RUNBOOK, `required-metrics.txt` (placeholder names flagged until T6), alert-* rules + cases, `compose.observability.yml`.
- T5 docs: README (sections listed in s4 `docs`), examples + consumer-examples rule/cases, `rabbitmq-verify.sh`.
- T6 live lane: `rabbitmq-live.sh`; fix required-metrics from a real scrape (owner/container run).
- T7 registration: items 1-11 of s6 (touches scripts/ outside the module: its own slice, run parity + monorepo selftests).
- T8 cards (s8).
T1 first; T2-T5 parallel after; T6 after T3-T4; T7 after T1; T8 last.

## 8. Cards (`prod-architect/cards/`)
Add `broker-rabbitmq` to `tools:` and an `## Alternatives` bullet ("Routed work queue with DLX, built with broker-rabbitmq: wins for per-message ack, routing and priorities without managing partitions") in: `log-vs-queue-messaging.md` (decision row about work queue vs log; currently tools broker-kafka, broker-nats, broker-sqs), `transport-and-rpc-choice.md` (tools line 7), and check `queue-in-the-database`, `backpressure-and-overload`, `exactly-once-read-process-write`, `stream-processing-semantics`, `cross-service-transactions`, `change-data-capture` for outbox/idempotent-consumer text (not read by me). The card lint checks `[tools: id]` against the module tree and requires at least one Alternatives bullet naming a real module id; update `coverage-ledger.tsv`/`index.tsv` if the lint demands (SCHEMA.md). Reverse link: module README "See also" names those cards (the docs rule can grep them). Consider a new card "outbox-and-idempotent-consumer" only if none exists (Q5).

## 9. Open questions for the owner
1. Pin 4.4.1 (newest, community support to 2027-07) or 4.3.8 (older; community ends 2027-01-31)? Brief assumes 4.4.1.
2. Who runs `docker buildx imagetools inspect` for per-arch digests (host is under a disk floor)?
3. Live-lane client: pinned python+pika image, or rabbitmqadmin-ng? Either adds a `cli.*` pin.
4. Ship management plugin (UI/HTTP API) at all? Brief says no (surface, `guest`), at cost of needing rabbitmqctl + client for checks.
5. Is an outbox/idempotent-consumer example in scope (README text only vs runnable)? Brief: README + gate on phrases only.
6. Language token `rabbitmq` and path `rabbitmq` (vs `amqp`): a name decision that fixes the registration tables.
7. Include a cluster profile (3 nodes) as a commented, untested compose override, as nats does in docs only?

## 10. Sources (fetched 2026-12-07 via page summariser; summarised, not quoted) and NOT verified
- https://www.rabbitmq.com/release-information (series table, 4.4.1 / 4.3.8 dates, support ends)
- https://hub.docker.com/_/rabbitmq (tags 4.4.1[-management][-alpine], env vars, default guest; licence not named)
- Registry API (auth.docker.io + registry-1.docker.io, HEAD manifests) and GitHub API release v4.4.1: digests above, published 2026-11-16, prerelease false
- https://www.rabbitmq.com/docs/quorum-queues (delivery-limit 20 since 4.0, counts failures only from 4.3; at-least-once DLX conditions; 32 priorities 4.3+; SAC; limits; majority/odd sizes; WAL 512 MB)
- https://www.rabbitmq.com/docs/consumers (consumer_timeout 30 min, quorum only as of 4.3, effects per protocol, policy key 3.12+; prefetch)
- https://www.rabbitmq.com/docs/confirms (confirms, mandatory/return, nack only on internal queue error, ack/nack/reject, requeue loops, idempotency)
- https://www.rabbitmq.com/docs/prometheus (plugin, 15692, endpoints, detailed metric names)
- https://www.rabbitmq.com/docs/definitions (local_filesystem import, skip_if_unchanged, no overwrite)
- https://www.rabbitmq.com/docs/access-control (guest loopback only, default_user first boot, regex permissions)
- https://www.rabbitmq.com/docs/memory (0.6 default, absolute in containers, publishers blocked), https://www.rabbitmq.com/docs/disk-alarms (50 MB default, set to RAM)
- https://www.rabbitmq.com/docs/metadata-store (Khepri only from 4.3), https://www.rabbitmq.com/docs/streams (retention, SAC 3.11, dedup), https://www.rabbitmq.com/docs/production-checklist (churn, odd nodes, 50K fds, TLS)
- Repo: origin/master prod-new/modules/broker-{nats,kafka}, scripts/tests/registration-parity-selftest.sh, monorepo-root tables, cards log-vs-queue-messaging / transport-and-rpc-choice; origin/goal/state notes/research/broker-nats.md (read only the head; brief-module-db.md and the kafka/sqs notes NOT read; check them for house rules before T1).
NOT verified: MPL 2.0 licence (memory); non-root uid of the image; `connection.blocked` notification wording (memory page silent); `password_hash`/`hashing_algorithm` field names; operator policies; `stream_queue` flag default; whether reject vs nack counts toward delivery-limit on 4.3+ (confirms page says reject counts and nack does not, quorum page says from 4.3 only real failures count: the live lane must decide it, do not assert it in docs); aggregated `/metrics` names; a `check_config`-style offline validator for rabbitmq.conf (none confirmed: the verify script may only be able to boot the pinned image and read `rabbitmq-diagnostics`); `channel_max` guidance; Khepri on 4.0/4.2; 4.4 release-note changes vs 4.3 (not read); kafka/sqs modules only skimmed by file list; nothing was run (no gate, no docker, no promtool).
