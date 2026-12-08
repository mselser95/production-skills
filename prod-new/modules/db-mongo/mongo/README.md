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
| `defaultMaxTimeMS` (`readOperations`) | 30000 ms, set once by `bootstrap/15-limits.js` via `setClusterParameter` | MongoDB 8.0 cluster parameter, not a config-file option: it covers find, aggregate (not `$out`/`$merge`), count, distinct, dbHash only; writes and createIndex are not limited. It applies to every user except one holding the `bypassDefaultMaxTimeMS` action (manual: "All queries run by the user ignore the value of the defaultMaxTimeMS parameter"); only `backup` holds it, through the custom role `backupNoLimit`, because `mongodump` cannot pass a `maxTimeMS`. `migrator` does not: its reads are small and a long one passes its own `maxTimeMS`, which overrides the default. The resource the action is granted on (`cluster: true`) is UNVERIFIED until the live lane runs. On a deployment still at featureCompatibilityVersion < 8.0 `15-limits.js` prints a WARN and skips (run `setFeatureCompatibilityVersion` 8.0, re-run init) rather than abort the roles and migrations. A runaway read aborting is not proven hermetically. |
| `operationProfiling` | `slowOp`, `slowOpThresholdMs: 100` (`conf/mongod.conf`) | slow operations to the log and `system.profile`; asserted by `mongo-check.sh` (CONF-PROFILER) and, at runtime, by `mongo-live.sh`. The `monitor` user (`clusterMonitor`) is expected to read `system.profile` (UNVERIFIED until the live lane runs). |
| backup | user `backup` (built-in `backup` role), `docker compose --profile backup run --rm --no-deps mongo-backup backup ID` | `bootstrap/backup.sh`: `mongodump --oplog` over TLS into `./backups`, then `mongo_backup_last_success_timestamp_seconds` in `backups/backup_last_success.prom` for the textfile collector; alerts `MongoBackupStale` (25 h) and `MongoBackupMetricAbsent`. The restore drill is in `mongo-live.sh`; scheduling and copying off-host are the operator's. |

## Migration lint (`scripts/mongo_migration_lint.py`)
A MongoDB "migration" is a mongosh script of index and collection operations (`migrations/NNNN_name.js`, run by `bootstrap/migrate.js` as the `migrator` role). The lint reads such a script as a TOKEN stream:
`//` and `/* */` comments, `'...'` `"..."` and template strings (a `${...}` expression inside a template is read as code), regular-expression literals, then every `name(...)` call with its arguments. A comment
marker inside a string, a `/*` inside a regex or a call inside a template therefore cannot hide an operation, and text in a comment or a string never triggers a rule. `mongo-check.sh` runs it over `mongo/migrations/`
with `indexes/*.json` as the declared-index reference (rule `MIGRATION-LINT`); a service's gate runs it over its own directory and must NOT pass `--allow-empty` (zero files scanned is a failure). One finding is
silenced by `// ddl-lint: allow <RULE> <reason>` on the call's line or on the comment line(s) directly above its statement (reason mandatory). Every rule has a bad and a good fixture in
`scripts/tests/js-lint-fixtures/`, plus mutants of the lint itself, all counted by `mongo-selftest.sh`.

| rule | what it refuses | why (MongoDB 8.0.34, seen unless marked documented) |
|---|---|---|
| `BACKGROUND-OPTION` | `background` in `createIndex` / `createIndexes` | accepted with either value and WRITTEN INTO the index spec (`"background": true`), yet there is one build path since 4.2 (documented): the flag states a belief the server does not hold. There is no foreground-blocking build on this version to flag instead |
| `DROP-INDEX-DECLARED`, `DROP-ALL-INDEXES` | `dropIndex(name \| key)` of an index `indexes/*.json` still declares; `dropIndexes()` / `dropIndex("*")` | the by-sku query went from `EXPRESS_IXSCAN` (1 document examined) to `COLLSCAN` (50000) after the drop; the explain gate FAILs a COLLSCAN. `dropIndexes()` left only `_id_` |
| `COLLMOD-VALIDATOR-NO-STAGING` | `collMod` with a literal `validator` and neither `validationAction: "warn"` nor `validationLevel: "moderate"` | the change succeeds at once; a document that already broke the validator stays readable but every later update of it fails (error 121) until the level is relaxed; after `warn` + `moderate` the same update passed. Stage it (`migrations/README.md`) |
| `UPDATE-MANY-UNBOUNDED` | `updateMany` / `deleteMany` / `remove` / `update` with `multi` and an empty filter | every document in one operation |
| `RENAME-COLLECTION`, `DROP-DATABASE`, `DROP-COLLECTION` | method or command forms | the old name is gone for every running client (seen: it vanished from `getCollectionNames()`); the rest is data loss |
| `ROLE-USER-CHANGE`, `SERVER-ADMIN` | `createUser` / `grant*` / `createRole` ..., `setParameter`, `shutdown`, `replSetReconfig`, `setFeatureCompatibilityVersion`, `fsync`, `killOp` ... | accounts belong to `bootstrap/10-roles.js`, server settings to its configuration; the `migrator` role is built to hold neither |
| `WRITE-WITHOUT-CONCERN`, `WRITE-CONCERN-WEAK` | a data write with no `writeConcern`; `w: 0` or `w: 1` | `getDefaultRWConcern` showed `w: "majority"` here, but the default depends on the topology (documented: an arbiter changes it); `w: 1` was acknowledged by the primary alone and `w: 0` returned no `n` at all |
| `SERVER-JS` | `eval`, `Function`, `mapReduce`, `$where`, `$function`, `$accumulator` | JavaScript run by the server or from a string; the module turns server-side JavaScript off in `conf/mongod.conf` (CONF-NOSCRIPT), so a `$where` would fail on this deployment; the lint catches it before the script runs |

Documentation read for the rules (not copied): the MongoDB manual pages on index builds, `collMod` and schema validation, write concern defaults, `renameCollection`, and the `dropIndexes` command.
What the lint cannot see: values held in variables or spreads (`{ collMod: c, ...opts }` has no literal validator, so no finding: the module's own gate checks the declarative schema file), dynamically built calls,
`load()`ed files, collection size, the real topology. It is a net, not a proof.
