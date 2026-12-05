# nats - NATS server with JetStream

One hardened NATS server (single node for dev and CI), streams and consumers as code, a dead
letter stream, and the monitoring that goes with it. Image pins are in `image.lock`.

```
bash bootstrap/gen-auth.sh secrets          # once: bcrypt auth.conf + password files (gitignored)
docker compose -f compose.yml -f compose.observability.yml up -d
make check-fast   # hermetic: pins, hardening, server.conf, stream/consumer policy, alerts, runbook
make verify       # pinned containers: nats-server -t, promtool check/test rules, compose config
make test         # a real server: auth refusal, apply-streams, dedup, DLQ, exporter scrape
```

## Core NATS or JetStream

Core NATS is at-most-once: a subscriber that is offline misses the message. Use it for
request/reply, cache invalidation and signals where loss is acceptable.
**No JetStream stream = no durability.** Anything whose loss is a bug (orders, ledger events,
outbox relays) must be published to a stream and consumed with an explicit ack.

## Durability: `sync_interval: always`

`conf/server.conf` sets `jetstream { sync_interval: always }`. The Jepsen analysis of NATS 2.12.1
(https://jepsen.io/analyses/nats-2.12.1, 2025-12-08) found that with the default lazy fsync
(about every two minutes) a simulated power failure lost 131,418 of 930,005 acknowledged
messages; it also found data loss from bit-flipped or truncated `.blk` files on a minority of
nodes. `always` fsyncs on every write, so an ack means the write reached the disk, at a
throughput cost you must measure on your own disks. It needs a restart to change. It does not
make a single node survive a lost disk: use 3 replicas on separate hosts in production
(`REPLICAS=3 sh bootstrap/apply-streams.sh`), checksumming storage, and restore drills.

## Security

- No anonymous access: no `no_auth_user`, no top-level `authorization`. Accounts are static in
  dev (`APP` for services, `SYS` as the separate system account) and come from the rendered
  `secrets/auth.conf` (bcrypt only). `make test` proves an anonymous client and a wrong
  password are refused.
- Auth is GENERATED, never hand-written: `auth.json` is the source of truth (users, bcrypt hashes,
  the subjects each service may publish, the consumers it may use). `scripts/nats-gen-conf.py`
  renders `secrets/auth.example.conf` in one canonical form and `make check-fast` requires the
  committed file to be byte-identical; `bootstrap/gen-auth.sh` renders the real `auth.conf` the
  same way. `conf/server.conf` is hand-written, but every config line must match one exact
  canonical line (no `;`, no `,`, no inline comments, no extra keys). No grammar is parsed twice.
- Secrets are owner-only: `secrets/` is 0700, `auth.conf` and the password files 0600 (bcrypt hashes
  are crackable offline). The server runs as the uid that owns them: on Linux set
  `NATS_UID=$(id -u) NATS_GID=$(id -g)` (see `.env.example`); Docker Desktop maps ownership.
  `make test` proves a 0600 file is readable by its uid and refused to another.
- Least privilege inside APP: `app` may publish only to `orders.>` and its consumer's next/info/ack
  subjects and subscribe only to `_INBOX.>`; it cannot delete streams or forge `$JS.EVENT`
  advisories into the DLQ. `admin` (used by `apply-streams.sh`) administers streams; keep its
  password out of services. `make test` proves each refusal.
- Monitoring (`/varz /jsz /healthz`) is on `127.0.0.1:8222` inside the container; the exporter
  joins the server's network namespace instead of widening the bind. `make test` proves 8222 is
  unreachable from the compose network.
- The official image defaults to root: compose sets `user: "10001:10001"`, a read-only root
  filesystem, `cap_drop: ALL`, `no-new-privileges`, pid/memory limits. The one-shot
  `volume-init` chowns the data volume and holds only `CHOWN`.
- Images by tag and index digest; nats-server must be at least 7 days old (checked from
  `server.release_utc`).

### Production: decentralized JWT

Production uses the operator, account, user chain (`nats auth operator|account|user add`, or
`nsc`), with `operator:` and `resolver { type: full ... }` in the server config, per-service
accounts with `max_file`/`max_streams` limits, and creds files as secrets. Edits to an account
take effect only after `nats auth account push`. Operator signing seeds are the crown jewels:
keep them offline. TLS for clients and routes (`tls { verify: true }`) is required there. None of
this is provable in the local gate (see NOT provable below).

## Streams and consumers as code

`streams/<NAME>.json` and `consumers/<STREAM>.<durable>.json` are natscli `--config` files,
applied by `bootstrap/apply-streams.sh` (idempotent). `scripts/nats-check.sh` rejects: not file
storage, no `max_age`/`max_bytes`, `discard` unset, no `duplicate_window`, replicas not 1/3/5, a
consumer that is not explicit-ack, has `max_deliver` -1 (infinite poison loop), is a push
consumer, or has an unbounded `max_ack_pending`.

- Publish with header `Nats-Msg-Id` = a stable business id and await the PubAck. A duplicate
  inside `duplicate_window` is stored once (`make test` proves it); after the window it is stored
  again, so size the window to cover your producers' retry horizon.
- Consume with a pull consumer; ack AFTER the side effect and use the acknowledged-ack variant
  (double ack), with an idempotent handler: an ack can be lost and the message redelivered.
  Terminate (`Term`) messages you know are permanent.
- Dead letters: JetStream has no built-in DLQ. `streams/DLQ.json` captures the
  `$JS.EVENT.ADVISORY.CONSUMER.MAX_DELIVERIES.>` advisory (fields: stream, consumer, stream_seq).
  Fetch the original with a direct get by `stream_seq`. The advisory is not stored unless this
  stream exists BEFORE the first failure. `ack_wait` equals `backoff[0]` because the server sets
  it that way and refuses an edit that differs.

## Clients (verify the version against each project's release page before pinning)

Go `nats.go` with the `jetstream` package, Rust `async-nats` (pre-1.0: pin exactly), Python
`nats-py`, Node `@nats-io/transport-node` + `@nats-io/jetstream`. All: name the connection,
reconnect forever with jittered backoff, a timeout on every request, awaited PubAck with
`Nats-Msg-Id`, drain on SIGTERM.

## NOT provable locally

Power-loss and disk-corruption durability (the Jepsen findings); host and AZ failure domains and
real partitions; the production JWT flow (operator keys, `account push`, rotation, revocation);
real PKI; throughput under load and the real cost of `sync_interval: always`; a 3-node cluster
profile is documented, not shipped or tested here.
