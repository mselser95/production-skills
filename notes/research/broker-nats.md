# broker-nats research note (2026-12-04)

Unit: broker / nats / path `nats`. Shape copied from `origin/master:prod-new/modules/db-postgres`
(`db/{compose.yml,image.lock,conf/,bootstrap/,observability/{alerts,exporter,required-metrics.txt,RUNBOOK.md,parity-check.sh}}`,
`scripts/{*-pin-check.sh,*-scrape-test.sh,*-ci-wired.sh,tests/*-selftest.sh}`, `module.json` with one unit).

## 1. Sources (V = fetched/run this session)

| Source | Took |
|---|---|
| V https://github.com/nats-io/nats-server/releases | v2.15.3 is "Latest" (2026-11-11); v2.14.10 same day; RC.2 of 2.15.4 and 2.14.11 on 2026-12-02 (pre-release, do not pin). 2.15.3 notes: auth-callout clients blocked from the callout subject, reply subjects no longer let the server make JetStream requests for a user, filestore recovery returns error instead of panic. |
| V https://jepsen.io/analyses/nats-2.12.1 (2025-12-08) | Section 9. |
| V https://docs.nats.io/nats-concepts/jetstream/streams | Defaults: storage File, retention Limits, discard Old, replicas 1, duplicate window 2m, max age/bytes/msgs unlimited ("set at least one limit"). |
| V https://docs.nats.io/learn/security/operator-mode | `nats auth operator/account/user add`, `nats auth account push`, config block `operator:`, `system_account:`, `resolver_preload`, `resolver { type: full dir allow_delete interval limit }`; edits need a push; user JWTs are not pushed; nsc-compatible store; full resolver refuses to start without a system account. |
| V https://docs.nats.io/running-a-nats-service/configuration | `authorization`, `accounts`, `no_auth_user`, `system_account` (default `$SYS`, not reloadable), `tls` reloadable. The page does NOT mention `-t`. |
| V https://docs.nats.io/reference/jetstream/advisory/max-deliver | Subject `$JS.EVENT.ADVISORY.CONSUMER.MAX_DELIVERIES.{stream}.{consumer}`; fields type `io.nats.jetstream.advisory.v1.max_deliver`, id, timestamp, stream, consumer, stream_seq, deliveries, domain. |
| V https://docs.nats.io/reference/config/jetstream/sync_interval | Value is a duration or `always` (alias `sync`); `always` = explicit sync per write, lower throughput. This page says "Requires Restart" (a search snippet said hot reload; the page wins). It states no default; the Jepsen text gives 2m. |
| V https://github.com/nats-io/prometheus-nats-exporter | Flags `-varz -jsz=<all|streams|accounts|consumers> -healthz -connz ...`, `-http_user/-http_pass`, default port 7777 path /metrics; image `natsio/prometheus-nats-exporter`. |
| V (web search, vendor/third-party, treat as secondary) Synadia DLQ blog, dev.to retry/DLQ | No built-in DLQ; capture the advisory into a stream (file, ~72h max age) and fetch the original by `stream_seq`; advisories are not persisted if nobody subscribes. |
| V docker run of the pinned images | `-t` flag, config errors, metric names (section 6). |
| UNVERIFIED (docs.nats.io restructured to /learn and /reference; the clustering, delivery/ack and client-guideline pages were not reached in the 30-call budget) | Raft/R3 facts, ack-kind semantics, client reconnect/drain behaviour below come from prior knowledge of the NATS docs. The implementer must re-fetch https://docs.nats.io/learn/jetstream (pages "Surviving node loss", "Delivery and acknowledgment", "Pull consumers in depth") before writing RUNBOOK text. |

## 2. Pinned versions

- nats-server **2.15.3** (2026-11-11), image `nats:2.15.3-alpine` (Docker Hub official image, `nats-server: v2.15.3` confirmed by run).
  Tag digest fetched by pull: `nats@sha256:558394a23dd3c36f2d3a64b51865fd09908010e80a542cea5e75c2af543ed62a` (11.3 MB).
  This is what `docker pull` reported for the tag; db-pin-check style code should still resolve the multi-arch index digest itself.
  Support window: UNVERIFIED (the releases page shows 2.14.x and 2.15.x both patched in parallel; no LTS label found).
  Policy: pin the highest stable, never an `-RC`; 2.15.4 is in RC, bump when final.
- The official image runs as root by default (`id` in the container = uid 0): set `user: "10001:10001"` in compose and a writable store_dir volume.
- Exporter: `natsio/prometheus-nats-exporter` **v0.20.3** (2026-10-21), `-version` prints 0.20.3;
  digest fetched: `natsio/prometheus-nats-exporter@sha256:4b8ddc1c86fec360b5cd3d5e1fbc6fb52bdafd5805bba3901cc52926538af255` (8.4 MB, from the `latest` tag, so re-resolve against `v0.20.3` when pinning).
- CLI/tools: natscli (`nats`) v0.5.2 (2026-11-18); nsc v2.15.1 (2026-11-23). Prefer `nats auth` (natscli) with nsc as the fallback; the stores are compatible.
- Clients (GitHub latest releases): nats.go v1.56.0, async-nats 0.53.0 (crate `async-nats`), nats.py v2.17.0 (PyPI `nats-py`), nats.js v3.5.0 (npm `@nats-io/transport-node` + `@nats-io/jetstream`; the old `nats` npm package is the v2 line, UNVERIFIED which package names v3.5.0 ships: check npm).
  Minimum release age: pin by lockfile and apply the repo's existing 14-day rule; all five were released 2026-11-16..17, so by 2026-12-04 they clear it.

## 3. Secure defaults

- No anonymous access: never ship `no_auth_user`, never `authorization` absent. `$G` (global account) is what unauthenticated clients land in when no auth is configured; the gate must fail if the config lacks either `operator:` or an `accounts` block with users.
- Two supported auth modes; the module should default to the static mode for the hermetic local stack and document JWT for production:
  1. Static: `accounts { APP { users: [{user, password: "$2a$...bcrypt"}], jetstream: enabled } SYS { users: [...] } }`, `system_account: SYS`. Passwords as bcrypt hashes (`nats server passwd`), and the config is rendered from secret files, not committed.
  2. Decentralized JWT (production): operator -> account -> user chain via `nats auth` / nsc; server config holds `operator:` JWT, `system_account:` public key, `resolver { type: full ... }`. Creds files and operator signing seeds are secrets; accounts only take effect after `account push`. A gate cannot prove push; list as NOT provable.
- Accounts are the isolation boundary (subjects, streams and consumers are per account). One account per service or tenant, exports/imports only by explicit declaration, a separate SYS account for monitoring/admin, JetStream enabled per account with `max_mem/max_file/max_streams/max_consumers` limits (account-JWT limits; reference page not read: UNVERIFIED field names).
- TLS: `tls { cert_file key_file ca_file verify: true timeout: 2 }` for clients, and in `cluster { tls {...} }` for routes; `http: ` monitoring port bound to 127.0.0.1 or an internal network only (monitor endpoints leak connection and account data). Reference the db-postgres `tls-init.sh` pattern for dev certs.
- Secrets as files (compose `secrets:`), config included via `include ./auth.conf`, which is rendered at start from secret files (UNVERIFIED that `include` of a secrets-mount works with `-t`; test it).
- Limits for DoS: `max_payload` (default 1 MB), `max_connections`, `max_control_line`, `write_deadline` (slow consumer cut-off), `ping_interval`/`ping_max`.
- Supply chain: image by digest, exporter by digest, nsc/natscli by checksum, non-root user, read-only root fs with a tmpfs and one data volume, `cap_drop: ALL`.

## 4. Core NATS vs JetStream

- Core NATS: at-most-once, fire-and-forget pub/sub and request/reply; no persistence, a disconnected subscriber misses messages. Use for ephemeral signals, service discovery, request/reply RPC, cache invalidation, telemetry where loss is acceptable.
- JetStream: persistence, replay, per-consumer ack and redelivery, at-least-once delivery, dedup for effectively-once publish. Use whenever a lost message is a bug: orders, ledger events, work queues, outbox relays.
- Rule for the module: services that need durability create a stream first; the README states "no JetStream stream = no durability".

## 5. Stream and consumer config as code

Keep declarative JSON in `nats/streams/*.json` and `nats/consumers/*.json`, applied by an idempotent script (`nats stream add --config`, `nats consumer add --config`, UNVERIFIED exact flags: confirm with `docker run natsio/nats-box ... --help`).

Stream defaults the module should force (a gate rejects the opposite):
- `storage: file`, `retention: limits` (or `workqueue` for single-consumer queues), `num_replicas: 3` in the cluster profile (1 only in the single-node dev profile), `max_age` set, `max_bytes` set (and `max_msgs_per_subject` where useful), `discard: old` for logs/events; `discard: new` + `discard_new_per_subject` for work queues where dropping old work is wrong (the publisher then gets an error, which is the backpressure signal), `duplicate_window` explicit (default 2m; raise to cover the producer retry horizon), `deny_delete`/`deny_purge` true on audit streams, `allow_direct` as needed.
- Exactly-once publish: the producer sets header `Nats-Msg-Id` = a stable business id and uses a synchronous/awaited publish (JetStream returns a PubAck; a duplicate returns `duplicate: true`). The window is bounded: a retry after the window stores a second copy. Dedup is per stream.
- Consumers: durable, `ack_policy: explicit`, `ack_wait` > worst-case processing, `max_deliver` finite (default -1 = infinite redelivery = poison-message loop), `backoff` list for redelivery delay (its length must be <= max_deliver, the server validates, UNVERIFIED exact rule), `max_ack_pending` bounded, `inactive_threshold` for ephemeral cleanup, pull consumer in services.
- Double ack: processing is "effectively once" only if the consumer acks AFTER the side effect and uses the acknowledged-ack variant (`AckSync` in Go; the server replies to the ack so the client knows it landed). Combine with idempotent handlers keyed by `Nats-Msg-Id` or `stream_seq`, because an ack can be lost and the message redelivered.
- DLQ: there is no built-in one. Pattern (sourced above): define a stream `DLQ` capturing `$JS.EVENT.ADVISORY.CONSUMER.MAX_DELIVERIES.>` (file storage, max_age ~72h, replicas 3), run a small worker that reads the advisory, fetches the original with the stream's direct-get by `stream_seq`, and republishes it to `dlq.<stream>.<consumer>` with context headers. Terminal failures that the handler already knows are permanent should `Term` the message instead of waiting for max_deliver. The advisory is NOT persisted unless that DLQ stream exists, so the stream must exist before the first failure.
- Gate ideas on the JSON files: every stream has replicas>=3 in the cluster profile, a max_age or max_bytes, a non-default `duplicate_window`, every consumer has `max_deliver > 0`, `ack_policy: explicit`, `ack_wait` set.

## 6. Clustering, durability

- JetStream replication uses Raft per stream and consumer plus a meta group (Raft) for assignments. A write commits when a majority (quorum) of replicas have it. R3 tolerates 1 node loss; R5 tolerates 2. 3 nodes is the minimum for a real cluster. 2 nodes gives no fault tolerance (quorum = 2). UNVERIFIED against the docs page this session (the page was not reached); it is standard Raft and consistent with Jepsen's write-up of "a majority is needed".
- Config: `cluster { name: C1, listen: 0.0.0.0:6222, routes: [nats://n1:6222, nats://n2:6222, nats://n3:6222], tls {...}, authorization {...} }`; each server needs a unique `server_name` and its own `store_dir`; all share the same `cluster.name`.
- Durability knob: `jetstream { sync_interval: always }` (restart required). Jepsen showed the default lazy fsync loses acknowledged data after a power failure or OS crash, so the module sets `always` for streams where loss matters and documents the throughput cost (the exporter exposes `gnatsd_varz_jetstream_config_sync_interval`, which a gate can check). Spread nodes over failure domains: R3 does not survive a correlated crash of all three without `always`.
- Backup: `nats stream snapshot` / `restore` (UNVERIFIED flags), tested in a drill; snapshots are per stream, not a cluster backup. Do not rely on file copies of `store_dir` of a running server.
- Compose cluster profile: 3 services on one network, `store_dir` volumes, healthcheck on `http://127.0.0.1:8222/healthz` (the image is alpine and has busybox `wget`; UNVERIFIED that wget exists, check; no `curl`).

## 7. Config validation (verified)

```
docker run --rm -v $PWD:/c:ro nats:2.15.3-alpine -t -c /c/ok.conf
 -> nats-server: configuration file /c/ok.conf is valid (sha256:...)
docker run ... -t -c /c/bad.conf   (field "bogus_key")
 -> nats-server: /c/bad.conf:2:1: unknown field "bogus_key"
```
`--help` line: `-t  Test configuration and exit`, plus `--test_reload <file>  With -t, test whether this configuration file can be reloaded`. Exit code: my probe piped through `tail`, so the exit code of the failing case was NOT captured; the selftest must assert `-t` returns non-zero on bad config (mutation: add an unknown field). `-t` validates syntax, field names and many values; it does not verify that referenced cert/creds files are correct for the cluster or that the operator JWT is trusted.

## 8. Observability

- Built-in monitoring: `http: 127.0.0.1:8222` gives `/varz /connz /routez /jsz /healthz /accountz`. `/healthz` returns ok, with `?js-enabled-only=true` and `?js-server-only=true` variants (UNVERIFIED query names).
- Exporter: `natsio/prometheus-nats-exporter:0.20.3`, `-varz -jsz=all -healthz http://nats:8222`, port 7777 /metrics. Verified live on a single node with no streams; metric names that exist:
  `gnatsd_healthz_status`, `gnatsd_varz_connections`, `gnatsd_varz_slow_consumers`, `gnatsd_varz_in_msgs`, `gnatsd_varz_cpu`, `gnatsd_varz_mem`, `gnatsd_varz_jetstream_stats_storage`, `..._stats_api_errors`, `..._stats_ha_assets`, `..._config_sync_interval`, `jetstream_server_total_streams`, `jetstream_server_total_consumers`, `jetstream_server_total_messages`, `jetstream_server_total_message_bytes`, `jetstream_server_max_storage`, `jetstream_account_storage_used`, `jetstream_account_max_storage`, `jetstream_server_jetstream_disabled`.
  Stream and consumer series (`jetstream_stream_*`, `jetstream_consumer_*`: num_pending, ack_pending, num_redelivered, cluster leader/replica lag) only appear once a stream exists: UNVERIFIED names; the scrape test must create a stream and list `/metrics` before freezing `required-metrics.txt`.
- Key alerts (thresholds are starting points, NOT sourced from an official doc; label them as such in rules):
  1. `gnatsd_healthz_status != 1` for 1m (server unhealthy) / `up == 0`.
  2. Slow consumers: `increase(gnatsd_varz_slow_consumers[5m]) > 0`.
  3. JetStream storage > 80% of `jetstream_server_max_storage` (needs max_storage set).
  4. Consumer lag: pending messages above a per-consumer budget and growing for 10m.
  5. Redelivery / ack pending rising; `max_deliver` advisories > 0 (DLQ depth).
  6. Cluster quorum: fewer than 3 servers up (`count(up{job="nats"}==1) < 3` for 2m); `ha_assets` change; no meta leader.
  7. Connections near `max_connections` (>80%); `gnatsd_varz_jetstream_stats_api_errors` rising.
  8. Sync interval not `always` on a durable stream cluster (config drift check).
- promtool: `promtool check rules` and `promtool test rules` with `nats.rules.test.yml` (copy the db-postgres pair); every alert needs a firing and a silent case; the required-metrics file is cross-checked against the live exporter output by `parity-check.sh`.

## 9. Jepsen NATS 2.12.1 (V, published 2025-12-08)

Tested 2.12.1 (some runs on 2.10.22/23), mostly R5 streams on 3 or 5 nodes. Findings: (1) 2.10.22 crash could delete a stream and its data, fixed 2.10.23 (#6888); (2) bitflips/truncation in `.blk` files on a minority of nodes lost acknowledged writes or split-brained (#7549, unresolved at publication); (3) snapshot corruption deleted a stream as "orphaned" (#7556, unresolved); (4) default lazy fsync (flush about every 2 minutes) lost 131,418 of 930,005 acknowledged messages in a simulated power failure (#7564, documented not fixed); (5) a single OS crash plus pauses/partition caused divergence and lost acks (#7567). Also: "always available" and "linearizable" claims conflict under CAP; membership-change docs were wrong, not tested.
Implications for the module: `sync_interval: always` for durable streams; R3 or R5 on separate hosts and disks; filesystem with checksums or ECC and monitoring of disk errors; do not treat a single ack as durable against power loss; run the DLQ and idempotent-consumer design above; restore drills; re-check whether 2.15.x resolved #7549/#7556/#7567 before claiming anything (UNVERIFIED: issue status after 2025-12-08). A fault-injection test cannot reproduce power loss in a container; mark as NOT provable.
Other literature: Raft paper (Ongaro, Ousterhout 2014) for the replication model; Jepsen is the only independent analysis found.

## 10. Client best practices (library versions in section 2)

All sections below except where tagged are from prior knowledge, UNVERIFIED this session (client docs not fetched). Verify with each repo README before shipping templates.

- Common: connect with creds/TLS, name the connection (`Name`), set max reconnect attempts to infinite plus jittered backoff, retain a bounded reconnect buffer (default 8 MB in nats.go) so publishes during a short outage are buffered rather than lost silently, register disconnect/reconnect/error callbacks that log and count, publish to JetStream with the awaited PubAck, set a per-call timeout/context on every request, flush before exit, drain on SIGTERM.
- Go `nats.go` + `jetstream` package (new API): `nats.Connect(url, nats.UserCredentials(f), nats.RetryOnFailedConnect(true), nats.MaxReconnects(-1), nats.ReconnectWait/ReconnectJitter, nats.Name)`, `js.Publish(ctx, subj, data, jetstream.WithMsgID(id))`, pull consumer with `cons.Consume(handler)` or `Fetch(n, FetchMaxWait)`, `msg.DoubleAck(ctx)`, `msg.NakWithDelay`, `msg.Term()`, `msg.InProgress()`, shutdown `nc.Drain()` (stops new subscriptions' delivery, processes in-flight, flushes, then closes). The legacy `nats.JetStream()` API is the old one: do not template it.
- Rust `async-nats`: `ConnectOptions::with_credentials_file(..).connection_timeout(..).retry_on_initial_connect().event_callback(..)`, `jetstream::new(client)`, `context.publish_with_headers(...)` with header `Nats-Msg-Id` then `.await` the returned ack future (two awaits: send, then ack), pull consumer `consumer.messages().await` or `fetch()`, `message.double_ack().await`, shutdown `client.drain().await` (or `flush`). Note async-nats is pre-1.0 (0.53): pin exact version.
- Python `nats-py`: `await nats.connect(servers, user_credentials=..., max_reconnect_attempts=-1, reconnect_time_wait=..., error_cb, disconnected_cb, reconnected_cb, closed_cb, name=...)`, `js = nc.jetstream()`, `await js.publish(subj, data, headers={"Nats-Msg-Id": id}, timeout=..)`, `psub = await js.pull_subscribe(subject, durable=..)`, `await psub.fetch(n, timeout=..)` (raises `TimeoutError` when empty, handle it), `await msg.ack_sync()` for double ack, `await nc.drain()` on shutdown; never block the event loop in callbacks.
- Node `nats.js` v3: modular packages (`@nats-io/transport-node`, `@nats-io/jetstream`): `connect({servers, authenticator: credsAuthenticator(..), maxReconnectAttempts: -1, reconnectTimeWait, name})`, `jetstream(nc).publish(subj, data, {msgID: id, timeout})`, pull via `consumer.consume()` / `fetch()`, `await m.ackAck()` for double ack, monitor `nc.status()` async iterator for disconnect events, `await nc.drain()` on SIGTERM. Check the exact package split on npm before templating.
- Pull over push for services: back-pressure and horizontal scaling by many workers on one durable; push consumers only for simple fan-out.
- Publish idempotently: same `Nats-Msg-Id` on every retry of the same business event, and retry on timeout/no-responders/`503`, never on a permanent API error.

## 11. Lint / format / static analysis

| Tool | Version | What | Run |
|---|---|---|---|
| `nats-server -t -c` | image 2.15.3 | syntax, unknown fields, many value checks | `docker run --rm -v ...:ro nats:2.15.3-alpine -t -c /c/server.conf` (verified) |
| `promtool check rules` / `test rules` | pin per db-postgres image.lock | alert syntax + unit tests | prom image by digest |
| `promtool check metrics` (optional) | same | scrape format | pipe `/metrics` |
| `jq empty` + JSON-schema check (own script) | jq pinned | stream/consumer JSON valid and policy (replicas, limits, max_deliver) | hermetic |
| `yamllint` / compose `docker compose config -q` | pin | compose validity | hermetic |
| `shellcheck` + `shfmt` | pin | scripts | per repo standard |
| `nats` CLI (natscli 0.5.2) via nats-box image | pin | apply streams, `nats server check` health checks (UNVERIFIED subcommand) | needs running server |
| `hadolint` | n/a, no Dockerfile unless we build one | skip |

No dedicated NATS formatter or linter exists; this is a gap, the repo gates cover it with the policy script.

## 12. Testing strategy

- Hermetic in CI: `-t` config valid and mutation-bad, JSON policy check, `promtool check/test`, pin check (digests, no `latest`), compose lint, secrets not committed, ci-wired.
- Container-based in CI (docker available, no network beyond the registry): start 1 node with auth, assert anonymous connect is refused, authed connect works, create stream from JSON, publish twice with the same `Nats-Msg-Id` and assert one stored (`duplicate`), scrape exporter and diff against `required-metrics.txt`. Under 1 minute with the alpine image.
- 3-node cluster: start, assert meta leader and an R3 stream, kill one node, assert publish still acks and the stream recovers (failure injection with `docker stop`); kill two and assert writes are refused. Runtime a few seconds each; keep inside the repo's 1-minute check budget by running it only on the broker's own change (cache by content).
- Consumer: `max_deliver: 2` with a handler that never acks, assert the advisory lands in the DLQ stream.
- Contract: stream/consumer JSON as the contract; client templates in each language have a hermetic mock-free integration test against the real container.
- NOT hermetic: power loss, disk corruption (Jepsen items 2, 3, 4, 5).

## 13. Papers and standards

- Jepsen NATS 2.12.1 (above): drives `sync_interval: always`, R3+, restore drills.
- Raft (Ongaro & Ousterhout, USENIX ATC 2014): majority quorum, 3 nodes minimum. Not fetched; cited from memory.
- NATS security model docs (operator/account/user, NKeys, JWT): isolation per account, no user list in the server.
- CIS/NIST: no NATS-specific CIS benchmark known (UNVERIFIED); fall back to Docker CIS items already used in db-postgres (non-root, read-only, no privileged).
- OWASP: monitoring port exposure and default creds map to Security Misconfiguration.

## 14. Proposed layout (file -> gate -> mutation that turns it RED)

```
nats/
  .env.example                 secrets-check            put a real password -> RED
  .gitignore                   secrets-check            remove ignore of secrets/ -> RED
  README.md                    docs-wired               delete the "no JetStream no durability" line -> RED
  compose.yml                  compose-lint + pin-check + hardening check   drop user: / cap_drop / use :latest -> RED
  compose.cluster.yml          cluster-test             set replicas 3 on 2 nodes -> RED
  compose.observability.yml    scrape-test              remove the exporter -> RED
  image.lock                   nats-pin-check           change tag without digest -> RED
  conf/server.conf             nats -t + auth-check     delete the accounts block (anonymous) -> RED
  conf/cluster.conf            nats -t + cluster-test   break a route -> RED
  conf/auth.example.conf       nats -t                  unknown field -> RED
  streams/*.json               stream-policy check      replicas 1 / no max_age / no duplicate_window -> RED
  consumers/*.json             consumer-policy check    max_deliver -1 / ack_policy none -> RED
  streams/DLQ.json             dlq-test                 remove the advisory subject -> RED
  secrets/*.example            secrets-check            real-looking key -> RED
  tls/tls-init.sh              tls-test                 plaintext listener enabled -> RED
  bootstrap/apply-streams.sh   bootstrap-test           stop being idempotent (second run fails) -> RED
  observability/exporter/exporter.env  parity-check     drop -jsz -> metrics missing -> RED
  observability/required-metrics.txt   parity-check     add a nonexistent metric -> RED
  observability/alerts/nats.rules.yml  promtool check   invalid expr -> RED
  observability/alerts/nats.rules.test.yml  promtool test   change a threshold -> RED
  observability/RUNBOOK.md     runbook-check (each alert has a section)   remove a section -> RED
  observability/image.lock     pin-check                unpinned exporter -> RED
module.json                    ci-wired / module-registry   missing unit entry -> RED
scripts/nats-config-check.sh, nats-pin-check.sh, nats-stream-policy-check.sh, nats-auth-check.sh,
        nats-scrape-test.sh, nats-cluster-test.sh, nats-dedup-test.sh, nats-dlq-test.sh, nats-ci-wired.sh
scripts/tests/*-selftest.sh    each script's selftest applies the mutation above and asserts non-zero exit
```
Module id `broker-nats`, unit `{id: "nats", kind: "broker", language: "nats", path: "nats"}`, placement `nats/**` and `scripts/**` to root.

## 15. NOT provable locally

- Power-loss and disk-corruption durability (Jepsen #7549 #7556 #7564 #7567); needs real hardware or fault-injecting filesystems.
- Multi-AZ/host failure-domain placement of the 3 nodes; real network partitions (Docker can approximate with `docker network disconnect`).
- JWT production flow: operator signing keys custody, `account push` to a real resolver, key rotation, revocation.
- Real TLS PKI/CA (dev certs only), cloud load balancers, managed NATS (Synadia Cloud).
- Throughput/latency under production load and the real cost of `sync_interval: always` on the target disks.
- Official status of fixes for Jepsen issues after 2025-12-08.

## Hand-back summary

Not part of the file's contract: see report.
