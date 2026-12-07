# mongo/ - MongoDB 8.0 database unit

Single-node replica set for dev and CI (keyFile, TLS-only, SCRAM-SHA-256, no published port),
roles `app` / `readonly` / `migrator` / `monitor` / `backup` / `root` (`bootstrap/10-roles.js`), `$jsonSchema` validators
(`schemas/`), migrations (`migrations/README.md`), an explain gate (`gates/explain-check.js` over `queries/`),
client defaults (`CLIENT.md`), exporter + alerts + runbook (`observability/`).

- `make check-fast`  static gate (`../scripts/mongo-check.sh`), seconds, no docker.
- `make verify`      check-fast + the mutation selftest + promtool rule tests (docker, pinned images).
- `make test`        the live run (`../scripts/mongo-live.sh`): real containers, roles, validators, explain, scrape.
Bump an image: edit `image.lock` (resolve the index digest with `docker buildx imagetools inspect`), the same
reference in `compose*.yml`, then `make test`. Never pin a release younger than 7 days.
Encryption at rest and auditing are not available on Community: use volume encryption.

Honest limits: `CLIENT.md` is documentation; `mongo-check.sh` only checks that its example URI carries the
settings, nothing enforces them in a service. The prod rule (3 data-bearing members, never 2 + an arbiter) is
guidance with NO mechanism here: no compose.prod.yml is shipped and no gate refuses an arbiter.

| setting | value | why |
|---|---|---|
| `defaultMaxTimeMS` (`readOperations`) | 30000 ms, set once by `bootstrap/15-limits.js` via `setClusterParameter` | MongoDB 8.0 cluster parameter, not a config-file option: it covers find, aggregate (not `$out`/`$merge`), count, distinct, dbHash only; writes and createIndex are not limited. One value for every role (no per-role limit exists). A per-operation `maxTimeMS` overrides it, which is the exemption path for a long migrator read; `mongodump` cannot pass one, so a dump of a very large collection may need the parameter raised for the window (UNVERIFIED, the live lane must show a dump survives). Behaviour (a runaway read aborting) is not proven hermetically. |
| `operationProfiling` | `slowOp`, `slowOpThresholdMs: 100` (`conf/mongod.conf`) | slow operations to the log and `system.profile`; asserted by `mongo-check.sh` (CONF-PROFILER) and, at runtime, by `mongo-live.sh`. The `monitor` user (`clusterMonitor`) is expected to read `system.profile` (UNVERIFIED until the live lane runs). |
| backup | user `backup` (built-in `backup` role), `docker compose --profile backup run --rm --no-deps mongo-backup backup ID` | `bootstrap/backup.sh`: `mongodump --oplog` over TLS into `./backups`, then `mongo_backup_last_success_timestamp_seconds` in `backups/backup_last_success.prom` for the textfile collector; alerts `MongoBackupStale` (25 h) and `MongoBackupMetricAbsent`. The restore drill is in `mongo-live.sh`; scheduling and copying off-host are the operator's. |
