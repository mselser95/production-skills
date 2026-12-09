# Pulsar unit (broker-pulsar)

A single-node Apache Pulsar 4.2.5 for development and CI, plus everything a team needs to take it to production
without re-deciding the basics: token authentication with a role per application, namespace-level permissions,
explicit retention / backlog quota / TTL on every namespace, schemas enforced, a dead-letter and a retry topic with a
documented consumer policy, Prometheus alerts with unit tests, and a runbook.

## Topology and why
`pulsar standalone` (RocksDB metadata store + BookKeeper + broker in ONE container): the simplest topology the project
documents as complete. A split broker / bookie / metadata-store stack is three containers with no extra proof on one box.
The production shape is NOT run here: 3 metadata-store nodes, at least 3 bookies, at least 2 brokers, managed-ledger
ensemble 3 / write quorum 3 / ack quorum 2 (the dev conf sets 1/1/1: a single bookie), TLS on 6651/8443, persistent
volumes. `conf/standalone.conf` is the same set of authn/authz keys a production broker.conf carries.

## Security model
- `authenticationProviders` = token (JWT, symmetric key in a file secret). No anonymous role.
- `superUserRoles` = `bootstrap-admin` (the admin step) and `broker-internal` (the broker's own clients). Apps are never
  superusers: each app role (`orders-app`, `audit-reader`) has a token of its own and ONLY the grants listed under
  `permissions` in `namespaces/namespaces.json` (`produce`, `consume`; never `functions`/`sources`/`sinks`/`packages`).
- Tenants, namespaces, topics, schemas and grants come from `bootstrap/apply.sh` (the admin step). Clients cannot create
  topics (`allowAutoTopicCreation=false`) nor change a schema (`isAllowAutoUpdateSchemaEnabled=false`).
- Nothing secret is committed: `bootstrap/init.sh` generates the key and every token with the pinned image's
  `pulsar tokens` tool into `secrets/` (ignored). Tokens expire (30 d admin/broker, 90 d apps): rotate by re-running init.
- `/metrics/` requires a token (`authenticateMetricsEndpoint=true`); the 4.2.5 default leaves it open.

## Retention, backlog, TTL (every namespace states all three)
Retention keeps ACKNOWLEDGED messages; the backlog quota bounds UNACKNOWLEDGED ones (policy per namespace:
`producer_exception` on orders so producers fail loudly, `consumer_backlog_eviction` on audit); the message TTL
acknowledges old unacknowledged ones. The broker refuses a backlog size quota larger than the retention size.

## Schema registry
Pulsar's built-in registry (stored in BookKeeper) is used: every topic has a schema uploaded by the admin step
(`schemas/string.json`), `schema-validation-enforce` is on (a client without a schema is refused), compatibility is
BACKWARD, and clients may not auto-update a schema. A schema change is a reviewed edit plus `bootstrap/apply.sh`.

## Consumer policy: retry and dead letter
The namespace carries `events`, `events-retry` and `events-dlq` (pre-created: clients cannot create topics). A consumer
must set: `enableRetry(true)`, `negativeAckRedeliveryDelay`, and
`deadLetterPolicy(maxRedeliverCount = 3, deadLetterTopic = events-dlq, retryLetterTopic = events-retry)`. Handler failure
-> `reconsumeLater(msg, delay)` (retry topic, redelivered later) or `negativeAcknowledge` (redelivery on the same
topic); after `maxRedeliverCount` redeliveries the message goes to the dead-letter topic. `pulsar/probe/DlqProbe.java`
exercises exactly this against a real broker.

## Commands
`make check-fast` (static gates, seconds) / `make test` (hermetic selftest, one mutation per rule) / `make verify`
(both; what CI runs per unit, well under two minutes) / `make live` (the live lane: real broker, auth, grants, retry,
DLQ, metrics; minutes, run it by hand before a release or after a broker config change, never part of `verify`).
`scripts/pulsar-up.sh` starts a dev stack.

## What this does not do
- No TLS (dev binds 127.0.0.1 only; a production broker needs `brokerServicePortTls`/`webServicePortTls` and certificates).
- No multi-node, geo-replication, tiered storage, functions/IO connectors, or Pulsar proxy/gateway.
- No exporter stack or Prometheus/Alertmanager deployment: `observability/prometheus-scrape.yml` is the scrape job only.
- No OIDC / external identity: roles are JWT subjects minted with a shared symmetric key (rotate by re-running init).
- No client library setup for your language; `DlqProbe.java` is a proof, not an SDK.
- No data migration, no backups of the bookie ledgers.
