# db-postgres

Pins the database image as ONE tested pair: plain PostgreSQL 18.x and, when the
service has time-series data, the TimescaleDB image whose bundled PostgreSQL has
the same minor. Pinned by tag plus INDEX digest in `db/image.lock`, never `latest`.
PostgreSQL 19 is deliberately not used yet (liability `pg19-reevaluate`).

- `bash scripts/db-pin-check.sh [lock] [--compose file...] [--non-db-build svc...]` - the offline gate (no
  network, no Docker; wired into `make gates`). Exit 0 ok / 1 failed / 2 nothing checked.
  A compose file is PARSED (PyYAML, `scripts/db_pin_compose.py`); each service running `postgres` or
  `timescale/timescaledb` must equal the lock's `tag@index-digest`, a file with no such service fails, and
  `build:`, `extends:`, `include:`, a `$` in an image and duplicate YAML keys are refused. A service with
  `build:` is accepted only when the invoker names it with `--non-db-build`. A missing parser is exit 2.
- `bash scripts/tests/db-pin-check-selftest.sh` - selftest plus mutation proof (run by `make selftests`).
  `SELFTEST_ONLY=<regex>` runs only the cases whose label matches (it fails when none does, and ends with a `filtered run:` line, never an `N ok` count).
  `SELFTEST_COUNT_ONLY=1` prints `would run: N ok` without executing a case; a last case in the suite fails when the hook and the run disagree.
- `bash scripts/db-pin-verify-live.sh [--pull] [lock]` - OPT-IN, needs Docker, NOT in `make gates`. Starts each
  image (`--cpus 1 --memory 1g`, no ports, container `dbpin-<pid>-<key>`, always removed) and compares
  `SHOW server_version`, `SHOW data_directory` and the Timescale `default_version` with the lock. Exit 0 / 1
  mismatch / 2 docker absent, image not local (use `--pull`) or not startable.
  Its selftest (`scripts/tests/db-pin-verify-live-selftest.sh`, fake `docker`) runs in `make selftests`.

## Contents and placement

Summary: PostgreSQL 18 image pin: one tested PostgreSQL + TimescaleDB pair, pinned by digest, with a static gate; born monitored (exporter overlay, required metrics, alerts with tests, scrape test).
Open liability: `pg19-reevaluate` (declared in `registries/waivers.yaml`; `module.json` is an assembler manifest and carries no liabilities).

What the module contributes (the human text of the former descriptive manifest):

| Path | Role |
| --- | --- |
| `module.json` | the assembler manifest: placement (`db/**` and `scripts/**` to the repository root), one unit `db` (kind `database`, language `sql`, path `db`); not copied into the assembled tree |
| `db/README.md` | this file |
| `db/compose.yml` | the plain PostgreSQL 18 stack with the hardened baseline (digest-pinned image, TLS init one-shot, secrets as files, no published port) |
| `db/compose.timescale.yml` | override: the Timescale image instead of plain PostgreSQL, for time-series data only |
| `db/conf/pg_hba.conf` | `scram-sha-256` only, TCP only over TLS, reject rules first, default deny |
| `db/conf/postgresql.conf` | the hardened PostgreSQL 18 baseline; replaces the data directory's own file |
| `db/conf/postgresql.timescale.conf` | the Timescale variant: the base file plus the extension's preload library |
| `db/bootstrap/README.md` | what runs before migrations (init hooks run once on an empty data directory) and the "Secrets" section |
| `db/bootstrap/roles.sql` | the role split, schema, grants and per-role limits; idempotent |
| `db/bootstrap/10-roles.sh` | init hook: runs `roles.sql`, feeding the role passwords on stdin so only SCRAM verifiers reach SQL |
| `db/bootstrap/backup.sh` | the on-demand `backup` service: `pg_dump -Fc` as `app_backup`, verified, then the freshness stamp (see `db/bootstrap/README.md`, Backup) |
| `db/bootstrap/20-extensions.sql` | extensions that must exist before migrations (`pg_stat_statements`); idempotent |
| `db/bootstrap/99-final.sql` | runs last: resets `pg_stat_statements` so the statistics start empty |
| `db/bootstrap/timescale/30-timescaledb.sql` | Timescale variant only: `CREATE EXTENSION IF NOT EXISTS timescaledb` |
| `db/bootstrap/tls-init.sh` | one-shot that generates a self-signed, development-only server certificate when none exists or it expires within 30 days |
| `db/.env.example` | optional `DB_SECRETS_DIR` to move the secrets directory |
| `db/.gitignore` | ignores `.env` and `.env.*` except `.env.example` |
| `db/secrets/.gitignore` | ignores every file in `db/secrets/` except `*.example` and itself |
| `db/secrets/db_*_password.example` | one placeholder per role password (app, backup, migrator, monitor, readonly, superuser); copy without `.example` and fill in |
| `db/observability/exporter-allowlist.txt` | the only flags and variables the exporter may start with; read by `parity-check.sh` and `db-scrape-test.sh` |
| `scripts/db-ci-wired.sh` | offline gate (`make gates`): parses `pr.yaml` and checks that job `db` runs `make db-test` with nothing that could make it pass without running |
| `db/image.lock` | the tested image pair (tags, per-platform digests, observed versions, verification date) |
| `scripts/db-pin-check.sh` | offline gate (`make gates`): no latest, index digest on every reference, PG 18, pair rule, tag/version/data_directory consistency, staleness; checks compose files against the lock |
| `scripts/db_pin_compose.py` | PyYAML parse of one compose file for the gate (services, build/extends refusal, duplicate keys) |
| `scripts/tests/db-pin-check-selftest.sh` | hermetic selftest and mutation proof of the gate (`make selftests`) |
| `scripts/db-conf-check.sh` | text check of both conf files: `auto_explain` preloaded in each (the Timescale file replaces the list), `timescaledb` first, auto_explain off by default, `log_analyze` off, `Parameters:` line off; comments stripped first |
| `scripts/db-migration-lint.sh` | tokenising, closed-world lint of migrations for locking / rewriting / destructive DDL and unknown statement kinds (rules table below); scanning zero files fails unless `--allow-empty` |
| `scripts/tests/db-sql-text-selftest.sh` | hermetic selftest of the two checks above: a red, a green and a mutation case per rule (`make selftests`); fixtures in `scripts/tests/ddl-lint-fixtures/` |
| `scripts/db-bootstrap-test.sh` | Docker test (`make db-test`, CI job `db`): starts the compose stack in a throwaway project and runs the SQL assertions; `--variant plain\|timescale` |
| `scripts/db-pin-verify-live.sh` | opt-in, needs Docker: starts each pinned image and compares its runtime facts with the lock; run when bumping the pair |
| `scripts/tests/db-pin-verify-live-selftest.sh` | hermetic selftest of the live verifier with a fake docker (`make selftests`) |
| `db/py/migrate.py`, `sqlclass.py`, `pgsession.py` | the forward-only migration runner (`--stream NAME --dir DIR`, a ledger in schema `app_meta`, one transaction per migration, an advisory lock, refuses an edited applied file) and the two helpers it shares with the outbox check; see `db/outbox/README.md` and the "Migrations" section of `db/bootstrap/README.md` |
| `db/compose.outbox.yml` | override: the outbox's relay secret and init hook (a fourth entry of `parity-check.sh`'s closed compose list; `scripts/db-outbox-check.sh` allows it only those two additions) |
| `db/outbox/` | the transactional outbox overlay (`compose.outbox.yml`): migrations, roles, a reference relay, alerts, runbook, client contract; `db/outbox/README.md` says what is and is not guaranteed |
| `scripts/db-outbox-check.sh` | static gate of the overlay (parses the SQL, the relay and the YAML; run by `db-bootstrap-test.sh` first), selftest `scripts/tests/db-outbox-selftest.sh` |
| `scripts/db-outbox-live.sh` | opt-in, needs Docker: the outbox against a real server (`--mutants` for the relay's behaviour mutants); the migration runner's live cases ride in it |
| `db/compose.observability.yml` | additive overlay: the postgres_exporter service (digest-pinned, read-only, non-root, no cap, no host port, monitor password as a file) |
| `db/observability/image.lock` | the pinned exporter and promtool images (same line format as db/image.lock) |
| `db/observability/exporter/exporter.env` | the exporter's non-secret connection settings (verify-full TLS, password file) |
| `db/observability/required-metrics.txt` | the monitoring contract: metric names a scrape must contain, one reason per line |
| `db/observability/external-metrics.txt` | series an alert uses that the exporter does not produce (the backup stamp, written by `bootstrap/backup.sh` into a textfile collector directory); not required by the scrape test |
| `db/observability/alerts/postgres.rules.yml` | Prometheus alert rules, each with severity, summary, description and runbook |
| `db/observability/alerts/postgres.rules.test.yml` | promtool unit tests: a firing and a non-firing case for every alert |
| `db/observability/RUNBOOK.md` | one section per alert: what it means and the first three checks |
| `db/observability/parity-check.sh` | offline gate: alerts, contract, tests, runbook anchors and the exporter overlay agree (PyYAML) |
| `scripts/db-scrape-test.sh` | Docker test (add to make db-test): starts db + exporter in a throwaway project, scrapes, asserts pg_up and every required metric; --mutate revoke-monitor must go RED |
| `scripts/tests/db-observability-selftest.sh` | hermetic selftest and mutation proof of the parity check, the overlay rules and the scrape test with a fake docker (make selftests) |

Assembly (`scripts/assemble.py`, manifest `unit` = database / sql): `db/**` and `scripts/**` are placed at the
repository root in BOTH layouts, so `db/image.lock` and `scripts/db-pin-check.sh` keep the `$here/../db` relationship
the scripts assume. This README therefore lands at `db/README.md` in both layouts and never collides with a service's
root `README.md`. Measured with the real assembler: db-postgres alone, and with each of service-go, service-rust and
service-python, assembles with exit 0 in layout `single` and in layout `monorepo` (no refusal); the module writes no
`repo.yaml` (none appeared in any of those eight assemblies; the inventory is not this module's).

## Slow statements: auto_explain and the DDL lint

### auto_explain (both variants): loaded, OFF by default

`auto_explain` is in `shared_preload_libraries` of BOTH conf files (`pg_stat_statements,auto_explain` and, because
`postgresql.timescale.conf` REPLACES the list, `timescaledb,pg_stat_statements,auto_explain`, `timescaledb` first).
`scripts/db-conf-check.sh` proves both lists offline; `db-bootstrap-test.sh` proves them on a running server.

Why it is off (`auto_explain.log_min_duration = -1`): a plan the server logs can carry the values of the statement.
An unnamed statement (most drivers) and the first executions of a prepared one are planned with the bound values
folded in (a CUSTOM plan), so the plan text shows `Index Cond: (customer_id = 42)`. Bound values stay out of the
duration line (`log_parameter_max_length = 0`) and out of a `Parameters:` line (`auto_explain.log_parameter_max_length = 0`),
but NOT out of a custom plan's `Index Cond` / `Filter`; `$1` shows only in a generic plan. The module's other logs keep
values out, so plans are an explicit, per-session decision, and the log is then as sensitive as the data. Choosing
"on at 250ms" instead would log every slow statement's values. The docs for PostgreSQL 18 say of these settings: "Only
superusers can change this setting" (as read on the page; PostgreSQL 15+ can also grant SET on a parameter to a role, and this module grants none).

| Setting | Value | Why |
|---|---|---|
| `auto_explain.log_min_duration` | `-1` | off; turn it on for ONE superuser session (below) |
| `auto_explain.log_analyze` | `off` | ANALYZE times every plan node of EVERY statement while it is on (the log decision comes after the run), so it taxes the whole workload |
| `auto_explain.log_buffers` / `log_timing` / `log_verbose` / `log_triggers` | `off` | the same per-node cost, or noise |
| `auto_explain.log_nested_statements` | `off` | statements inside functions are not planned into the log |
| `auto_explain.log_format` | `text` | readable in `docker logs`; `json` only for a tool |
| `auto_explain.log_parameter_max_length` | `0` | drops the `Parameters:` line (default -1 = all values); does not touch constants inside a custom plan |

Investigation, as a superuser, in the session that runs the statement: `SET auto_explain.log_min_duration = '250ms';`
(and `SET auto_explain.log_analyze = on;` for actual rows and times; cost: every statement of that session is timed).
Then read the log and `RESET` it. `db-conf-check.sh` refuses a committed default other than `-1`, `log_analyze` on,
or `auto_explain.log_parameter_max_length` other than 0.

Reading a plan from the log (`docker logs <container>` or the host's log driver):

```
LOG:  duration: 412.3 ms  plan:
        Query Text: SELECT ... FROM app.orders WHERE customer_id = $1
        Index Scan using orders_customer_idx on orders  (cost=0.29..8.31 rows=1 width=40)
          Index Cond: (customer_id = 42)
```

Read it from the innermost node: the node type (`Seq Scan` over a large table where an index was expected is the usual
finding), `cost=startup..total` and `rows` are the planner's estimates (without ANALYZE there are no actual numbers).
Note the `Index Cond` above shows 42, not `$1`: that is a custom plan, and the value is in the log. Match the entry to
`pg_stat_statements` by the `Query Text`. A literal written INLINE in the SQL text is part of the text and is logged
(see the comment in `postgresql.conf`).

### The DDL lint

`bash scripts/db-migration-lint.sh [--allow-empty] [--] <dir-or-file>...` TOKENISES every `*.sql` file the way the server
and psql read it (ASCII whitespace only, `--` comments ended by `\n` or `\r`, nested `/* */`, `''` and `E'..'` strings,
`$tag$..$tag$`, `"quoted"` and `U&"quoted"` identifiers, `$1`), then judges the statements; it reports one
`FAIL <RULE> file:line: reason` per finding (exit 1). Zero files scanned is exit 1 (`FAIL EMPTY`): a renamed or missing
migrations directory must not read as a pass. This module ships no migrations, so its own gate (`db-bootstrap-test.sh`, and the
selftest) passes `--allow-empty` with a comment saying so; the gate of a service that has migrations must not. Exit 2 means
nothing was judged: an undecodable file, a NUL byte, an unterminated comment, string, quoted identifier or dollar quote, a
symlinked directory, a directory named `*.sql`, a usage error.

**What it is: a closed world.** A statement kind the lint has no judgement for is a finding (`UNRECOGNISED-STATEMENT`), never a
pass. It is the CI/review gate for a service's migrations. The runner (`db/py/migrate.py`) does not call it: the runner
refuses at apply time, with the stricter allowlist of `db/py/sqlclass.py` (no `DROP`, no `GRANT` but the outbox's, no
`CONCURRENTLY` outside a `-- migrate:no-transaction` file, no data change, no `DO`). A service that migrates with the runner
meets both; a service that uses another tool (goose, flyway, dbmate) is held to this lint and to review.

| Rule | Flags | Reason |
|---|---|---|
| `INDEX-NOT-CONCURRENTLY` | `CREATE INDEX` without `CONCURRENTLY` on a table not created earlier in the same file | blocks every write for the whole build |
| `CONCURRENTLY-IN-TRANSACTION` | `CREATE/DROP INDEX`, `REINDEX` with `CONCURRENTLY` between `BEGIN` and `COMMIT` (`COMMIT AND CHAIN` stays inside) | the server refuses it; the migration fails half-way. Only an EXPLICIT transaction is known: a tool that wraps every file in one is not (the runner refuses `CONCURRENTLY` itself) |
| `ADD-COLUMN-NOT-NULL-NO-DEFAULT` | `ADD COLUMN ... NOT NULL` with no `DEFAULT` on an existing table | fails on any existing row |
| `ADD-COLUMN-REWRITES` | `ADD COLUMN` with a volatile `DEFAULT` (`random`, `gen_random_uuid`, `clock_timestamp`, `nextval` ...), `serial`, `IDENTITY` or `GENERATED ... STORED` on an existing table | rewrites the table under `ACCESS EXCLUSIVE` |
| `CONSTRAINT-NOT-VALID` | `ADD [CONSTRAINT x] FOREIGN KEY` / `CHECK` without a top-level `NOT VALID` on an existing table | the validating scan holds a write-blocking lock; add it `NOT VALID`, then `VALIDATE CONSTRAINT` |
| `ADD-UNIQUE-PK-BUILDS-INDEX` | `ADD [CONSTRAINT x] UNIQUE` / `PRIMARY KEY` / `EXCLUDE` on an existing table without `USING INDEX` | builds the index under a write-blocking lock; `CREATE UNIQUE INDEX CONCURRENTLY` first, then `ADD CONSTRAINT ... USING INDEX` |
| `SET-NOT-NULL-SCANS` | `ALTER COLUMN ... SET NOT NULL`, or `ADD [CONSTRAINT x] NOT NULL` (PostgreSQL 18) without `NOT VALID`, on an existing table | full scan under `ACCESS EXCLUSIVE` unless a validated `CHECK (col IS NOT NULL)` already proves it (then suppress with that reason) |
| `ALTER-COLUMN-TYPE` | `ALTER COLUMN ... [SET DATA] TYPE` | usually rewrites the table under `ACCESS EXCLUSIVE` |
| `NO-LOCK-TIMEOUT` | DDL on an existing table with no EFFECTIVE `lock_timeout` in force before it | the DDL queues behind a long transaction and every later query queues behind it. Not effective: `0`, `DEFAULT`, `RESET`, an unreadable value, one over 300 s, `SET LOCAL` outside `BEGIN..COMMIT` or after its `COMMIT`/`ROLLBACK`, a `SET` undone by `ROLLBACK`. `statement_timeout` is not required |
| `DROP-WITHOUT-ACK` | `DROP` of anything (table, column, view, schema, type, `DROP INDEX` without `CONCURRENTLY` ...) and `TRUNCATE` | data or objects lost: needs the suppression below as the acknowledgement. Not checked after a `-- +goose Down` or `-- migrate:down` (dbmate) marker: a down section drops what the up section made; no other tool's marker is recognised |
| `RENAME-WITHOUT-ACK` | `ALTER TABLE ... RENAME`, `ALTER INDEX/VIEW/... RENAME` | a running reader still uses the old name |
| `UNBOUNDED-DML` | `UPDATE` / `DELETE` with no top-level `WHERE` on a table not created in the file | one statement, one transaction, the whole table |
| `BLOCKING-MAINTENANCE` | `REINDEX` / `REFRESH MATERIALIZED VIEW` without `CONCURRENTLY`, `CLUSTER`, `VACUUM FULL`, `LOCK`, `ALTER TABLE ... SET TABLESPACE/LOGGED/UNLOGGED/ACCESS METHOD` | `ACCESS EXCLUSIVE` or a rewrite |
| `PRIVILEGED-STATEMENT` | `CREATE/ALTER/DROP ROLE|USER|GROUP|EXTENSION`, `SET ROLE`, `SET SESSION AUTHORIZATION`, `OWNER TO`, `ALTER DEFAULT PRIVILEGES`, a role-membership `GRANT/REVOKE`, `GRANT` to `PUBLIC` | who may do what is the bootstrap's business |
| `SETTING-CHANGE` | `SET` / `RESET` of any setting but `lock_timeout`, `statement_timeout`, `idle_in_transaction_session_timeout`, `client_min_messages`; `RESET ALL`; `ALTER SYSTEM` | `search_path` and `standard_conforming_strings` change how the rest of the file is read |
| `DYNAMIC-SQL` | `DO`, `PREPARE`, `EXECUTE`, `CALL`, a `CREATE FUNCTION/PROCEDURE` whose body runs `EXECUTE` | SQL this lint never reads |
| `FILE-ACCESS` | `COPY` | server files, `PROGRAM`, or inline data the lint cannot tokenise |
| `DEFINER-WITHOUT-SEARCH-PATH` | `SECURITY DEFINER` routine without `SET search_path = ...` in its header | privilege escalation through the caller's `search_path` |
| `FUNCTION-NOT-ALLOWLISTED` | a function CALLED anywhere in any statement (SELECT list, `FROM` set-returning functions, `VALUES`, `SET`, `WHERE`, `DEFAULT`, `CHECK`, index expressions, `USING`, CTAS and view bodies) that is not on the allowlist below; `pg_catalog.<name>` counts, any other schema does not; a quoted name is the same name; `OPERATOR(...)` and a cast to `regproc`/`regprocedure`/`regoper`/`regoperator` never count | `pg_read_file`, `dblink`, `pg_terminate_backend` or a user function run when the statement does, inside an allowed `INSERT`/`CREATE TABLE AS`/materialized view. A known-volatile allowlisted function in `ADD COLUMN ... DEFAULT` on an existing table is also `ADD-COLUMN-REWRITES` (`now()` is stable: evaluated once, no rewrite) |
| `UNRECOGNISED-STATEMENT` | a kind outside the allowlist: anything but `BEGIN/COMMIT/ROLLBACK/SAVEPOINT`, `SET` of the four settings, `CREATE TABLE/INDEX/SEQUENCE/VIEW/MATERIALIZED VIEW/TYPE/DOMAIN/SCHEMA/FUNCTION/PROCEDURE/TRIGGER`, `ALTER TABLE` (`ADD/ALTER/DROP/VALIDATE/RESET/REPLICA/CLUSTER/SET (...)`, `ENABLE ROW LEVEL SECURITY`, `FORCE ROW LEVEL SECURITY`, `ENABLE TRIGGER <name>`; every other `ENABLE/DISABLE` form, and `NO FORCE`, is `PRIVILEGED-STATEMENT`), `COMMENT ON`, `INSERT`, `UPDATE/DELETE`, object `GRANT/REVOKE`, `ANALYZE`, `VACUUM`, and a `SELECT` of bare literals | the lint cannot judge it: read it, then acknowledge with a reason |

Function allowlist (113): `abs`, `age`, `array_agg`, `array_append`, `array_cat`, `array_length`, `array_to_string`, `avg`, `bool_and`, `bool_or`, `btrim`, `cardinality`, `cast`, `ceil`, `ceiling`, `char_length`, `clock_timestamp`, `coalesce`, `concat`, `concat_ws`, `count`, `date_part`, `date_trunc`, `dense_rank`, `exp`, `extract`, `first_value`, `floor`, `gen_random_uuid`, `generate_series`, `greatest`, `json_agg`, `json_array`, `json_arrayagg`, `json_exists`, `json_object`, `json_objectagg`, `json_query`, `json_scalar`, `json_serialize`, `json_table`, `json_value`, `jsonb_agg`, `jsonb_array_length`, `jsonb_build_array`, `jsonb_build_object`, `jsonb_typeof`, `lag`, `last_value`, `lead`, `least`, `left`, `length`, `ln`, `log`, `lower`, `lpad`, `ltrim`, `make_interval`, `max`, `md5`, `merge_action`, `min`, `mod`, `normalize`, `now`, `nullif`, `octet_length`, `overlay`, `pg_current_xact_id`, `position`, `power`, `random`, `rank`, `regexp_replace`, `replace`, `right`, `round`, `row_number`, `rpad`, `rtrim`, `sign`, `split_part`, `sqrt`, `statement_timestamp`, `string_agg`, `string_to_array`, `substr`, `substring`, `sum`, `timezone`, `to_char`, `to_date`, `to_json`, `to_jsonb`, `to_number`, `transaction_timestamp`, `treat`, `trim`, `trunc`, `unnest`, `upper`, `xmlagg`, `xmlcomment`, `xmlconcat`, `xmlelement`, `xmlexists`, `xmlforest`, `xmlparse`, `xmlpi`, `xmlroot`, `xmlserialize`, `xmltable`. Syntax is not a call: 53 keywords (reserved and col_name ones such as `ON`, `CHECK`, `VALUES`, `LOCALTIMESTAMP`, `FOR`, `LATERAL`, `GROUPING`, `TO`, and 33 unreserved or type_func_name ones that a function could also be called, each accepted only where the grammar puts it: `ON CONFLICT (`, `GROUPING SETS (`, `GROUP BY ROLLUP|CUBE (`, `PRIMARY|FOREIGN KEY (`, `) OVER (`, `) FILTER (`, `PARTITION BY RANGE|LIST|HASH (`, `AS IDENTITY|ENUM (`, `a LIKE|ILIKE|OVERLAPS|JOIN|SET (` after an operand, `TABLESAMPLE BERNOULLI (`, `JSON_TABLE ... COLUMNS (` ...; `SELECT cube(1)` or `x = like('a')` is a call), plus type modifiers such as `varchar(10)`, `numeric(10,2)`, `timestamptz(3)`. A name after `TABLE`, `INTO`, `REFERENCES`, `ON` of a `CREATE INDEX`, `AS`, `FUNCTION` and the like is a table or routine name, not a call. A function body (`$$...$$`) is one opaque token and is not scanned; only the header is. A `CREATE TRIGGER ... EXECUTE FUNCTION|PROCEDURE f()` must name a function created by an earlier migration of the same scanned set (a trigger can attach any existing function to a table). The shipped outbox migrations needed no suppression.

Never suppressible: `PSQL-META` (a backslash command or a `:variable` outside quotes: psql, which the runner feeds files through,
executes or rewrites it before the server sees anything), `EMPTY-MIGRATION` (no statement in the file), and the suppression's own
findings below.

A table made by `CREATE TABLE IF NOT EXISTS` counts as existing (it may have been there). Names compare as the server compares them
(unquoted folds to lower case, `"Quoted"` keeps its case), schema-qualified as written.

Suppress with `-- ddl-lint: allow <rule> <reason of 10+ characters>`. A suppression belongs to exactly ONE statement: the one that
has code on the comment's own line (a comment at the end of a line), else the one whose lines contain it, else the NEXT one; it
never reaches a following statement. Only `--` comments count (the same text in a string or a `/* */` comment is text). A short or
missing reason is `NO-REASON` and suppresses nothing; an unknown rule name is `UNKNOWN-RULE`; a suppression that silences nothing is
`UNUSED-SUPPRESSION`. Every honoured suppression is printed (`SUPPRESSED <rule> file:line: reason`) and counted in the last line.
For `NO-LOCK-TIMEOUT` the comment may be anywhere in the file. There is no file-wide, environment or flag switch.

Refused on purpose, and not suppressible: an array slice `a[1:2]` is a psql `:variable` to psql (it would interpolate `:2` if such a variable were set), so it is `PSQL-META`. A space does not help the server (`a[1 :2]` still ends in `:2`): keep slices out of migrations (put them in a view or function body, which is opaque to the lint).

What it does not catch (same class as the opaque function bodies, one line each): attribute notation `SELECT t.fn FROM t` calls a one-argument composite-type function with no parentheses; a user-defined operator (`'x' ### 'y'`; only `OPERATOR(schema.op)` is caught); `CAST(x AS user_type)` runs the type's input function; `generate_series(1, huge)` is a size risk, not a safety one.

What it cannot see: the body of a `DO` block or routine (one opaque token; only `EXECUTE` in it is looked for); a statement split
across files; tables created in an EARLIER migration count as existing (that is the point), a table created in the same file as
new; schema aliases and `search_path` (`t` and `public.t` are two names); a tool that wraps files in a transaction, goose/dbmate
`NO TRANSACTION` directives; table size or traffic; whether a `NOT VALID` constraint is ever validated; `WHERE true`; the effect of
`CREATE TRIGGER`/`RULE`/`POLICY`; a `lock_timeout` set any way but a `SET` statement. Nothing here was run against a server: every
rule is a reading of the text.

Honest status: nothing wires this lint into a generated service's gate yet, and in THIS repository it scans zero files
(`--allow-empty`: the module ships no migrations) plus the outbox overlay's three (`db-outbox-check.sh`). What is proven is the lint's
behaviour on its fixtures (`scripts/tests/db-sql-text-selftest.sh`: a red case and a detector-level mutation per rule and per
tokenizer property), not any real service migration.

## The bootstrap test (Docker)

`bash scripts/db-bootstrap-test.sh [--variant plain|timescale]` starts the module's compose stack in a
throwaway project (`dbboot-<pid>`, always removed) and runs the SQL assertions (roles, SCRAM, TLS, settings,
timeouts, hba rule table, role memberships, connection limits, container capabilities, secrets, statistics and
log leaks, certificate renewal, persistence) against the real server. A fresh machine pulls the pinned images itself. It ends with
one line, `db-bootstrap-test: N assertions, N ok, 0 failed (<image>)`. Exit 0 pass / 1 an assertion failed or the
database never became healthy (the run ends right after the 30 s health wait) / 2 could not start.

- Locally: `make db-test` runs the plain image, then the Timescale variant, and stops at the first failure
  (about a minute, needs Docker). It is in no aggregate target (`check-fast`, `gates`, `selftests`).
  `make db-test DB_VARIANT=plain|timescale` runs one variant only (the scrape promtool check rides `plain`, the
  revoke-monitor mutation `timescale`).
- In CI: job `db` in `.github/workflows/pr.yaml` is two parallel legs (matrix `variant: [plain, timescale]`,
  `fail-fast: false`, `DB_VARIANT` from the matrix) that each run `make db-test` on `ubuntu-latest` (timeout 10 minutes).
  It always starts and reports; a first step diffs the pull request against its base and, when nothing under
  `prod-new/modules/db-postgres/`, the Makefile or the workflow changed, prints `db: skipped: no database change`
  and ends green (so a required check never hangs on a skipped job). Pushes to master always run it.
  `make gates` also runs `bash scripts/db-ci-wired.sh`, which PARSES `pr.yaml` (python3 + PyYAML; a missing
  parser is exit 2) and claims exactly this: job `db` has the change-detection step (id `changed`) EQUAL to the text
  pinned in the script (its `env` and whole `run`; only `name` is free), the PyYAML and image pre-pull steps before
  the gate, and one `make db-test` step whose `run` is exactly `make db-test`, whose `if` is exactly
  `steps.changed.outputs.run == 'true'` (and that step runs before it), and which carries only
  `name`/`run`/`if`/`id`/`timeout-minutes`; earlier steps carry only `name`/`uses`/`with`/`run`/`if`/`id`/`env`/
  `continue-on-error` with no `MAKE*`/`SHELL`/`PATH` env and no `GITHUB_ENV`/`GITHUB_PATH` write; the job carries only
  `name`/`runs-on`/`timeout-minutes`/`steps`, with `timeout-minutes` >= 10. Not judged: shell in EARLIER steps (a
  step that rewrites the Makefile or a dotfile) and third-party `uses:` actions before the gate; review covers
  those. If the change-detection step is edited on purpose, the pin is a one-line update in `scripts/db-ci-wired.sh`
  (`CHANGED_PIN`). (A grep for the line is satisfied by a comment.)
- GitHub runners are linux/amd64 and the lock's runtime facts were observed on arm64 only. The `db` job has
  run green once on `ubuntu-latest` (linux/amd64) for this module's pull request, at an earlier commit than
  the secrets, hardening and leak-check changes; it has NOT been observed on the current head, so nothing
  here claims the current test passes on amd64. The lock's runtime facts are still arm64-only.
- The stack needs its secret files first (`db/bootstrap/README.md`, "Secrets"); the test generates throwaway
  ones in a scratch directory.

## Monitoring (born monitored)

Every database this module creates ships with a metrics exporter, a list of metrics that MUST exist, alert
rules with tests, and a scrape test. All of it lives under `db/observability/` plus one additive overlay.

- `db/compose.observability.yml` - adds `exporter` (postgres_exporter, pinned by tag and index digest in
  `db/observability/image.lock`). Read-only root, `cap_drop: [ALL]`, `no-new-privileges`, uid 65534, limits, a
  healthcheck that needs `pg_up 1`, waits for a healthy `db`. It logs in as `app_monitor` (member of `pg_monitor`,
  not superuser) with `sslmode=verify-full`, the password only as a FILE (`db_monitor_password` secret). The
  port is NOT published: reach it on the compose network as `exporter:9187`, or opt in with a file of
  your own OUTSIDE `db/`, passed as one more `-f` (any other compose-named file inside `db/` is refused; a file you pass from OUTSIDE `db/` is never read by `parity-check.sh`, so what it adds is your responsibility), that adds `ports: ["127.0.0.1:9187:9187"]`. Use it with
  `docker compose -f compose.yml [-f compose.timescale.yml] -f compose.observability.yml up -d`. Keep no `.env`
  in `db/`: compose loads it on its own and would substitute `${VAR}` from it, so `parity-check.sh` refuses one.
  THE GUARANTEE (it is about files): no file under `db/` - whatever its name or extension, at any depth - defines
  the exporter service other than the overlay, and no compose-shaped file exists there beyond the three listed; a
  directory reached through a symbolic link is refused; so any `docker compose` command that only names files under
  `db/` gets the pinned exporter. A file from OUTSIDE `db/` passed with `-f`, or a compose file fed on stdin, is
  outside what this check reads and is the caller's responsibility. `parity-check.sh` enforces it by walking `db/`
  recursively and judging EVERY regular file by its content, because compose merges any file passed with `-f`,
  whatever it is called, and JSON is YAML. EVERY `.yml`/`.yaml` file (any case, any depth), compose or not, must be
  a single plain YAML document (no tags, no merge keys, no duplicate keys) and is loaded with a strict loader, so
  that what the check reads is exactly what compose merges; one that cannot be read is `COMPOSE-UNREADABLE-FILE`
  (for the three listed files this exits 2, fail closed). Files with any other name are read leniently, only to
  find compose-shaped content: all documents of a multi-document stream, unknown tags (`!override`, `!reset`) and
  merge keys accepted. A file that does not parse is read once more with every TAB that is not leading
  indentation replaced by one space (PyYAML rejects `a: 1<TAB># c`, compose's parser accepts it); if it parses then,
  it is judged like any other file (and a finding says "read after replacing tabs, as compose does"). Skipped
  without a finding: binary files (a NUL byte in the first 8 KiB; UTF-16 with a BOM is text), files that are not
  UTF-8 (compose rejects both), and files that parse neither way when they are PROSE or a SCRIPT: a line that starts
  with three backticks or three tildes (Markdown) or a first line `#!`. The reason is one premise: a YAML parser
  rejects such a line at column 0 after a mapping (checked for PyYAML here; compose's Go parser is not run by
  this check), so compose could not merge that file either. Every other file that parses neither way and has a
  line at COLUMN 0 starting `services:`, `"services":` or `include:` (the top-level keys of a block-style compose
  document), or starts with `{` and has such a key, is `COMPOSE-UNREADABLE-FILE` (fail closed: it looks like a
  compose file and cannot be read). Consequences, on purpose: a SQL file or text file with a column-0 `services:`
  line and no fence is refused, whenever the file does not parse as YAML: so is a `.properties` file with
  `key=value` lines around a column-0 `services:` line, a plain-text note whose other lines break the YAML, and a
  Markdown file WITHOUT a code fence around its snippet and with prose after it. A file that does parse and has no
  `services` MAPPING is not compose-shaped and is left alone (a one-line `services: a,b` is a scalar; a note that is
  nothing but `services:` and indented text is one multi-line scalar); a file of a different kind
  with a top-level `services` mapping (a Helm `values.yaml`, say) is a compose-shaped file and is refused: keep such
  files outside `db/`. A refusal names the line of the key and, when the parser reports one, the line of its error
  (never the line's text); if the file is not a compose file, move it out of `db/` or rename that key. A file over
  1 MiB is not parsed unless a line starts `services:` / `"services":` / `include:` at ANY indentation (the whole file
  is scanned as text, cheap; a dump starting `include/x.sql` is not a key) or its first significant character is `{`;
  one that has one is parsed in full and judged the same way, except that when it does not parse it is refused only
  if the key line has the smallest indentation among the non-blank, non-comment lines of its first 64 KiB counted from its first code line, however long a leading comment header is (a
  top-level key of an indented document), else it is skipped (a `    services: text` line deep in a SQL dump is not
  a compose key). Cost: a compose-shaped text file is parsed in pure Python at about 4 s per MiB, so a large
  generated YAML under `db/` slows every check; keep large generated files out of `db/`. Over 64 MiB a file is not read at all and is
  `COMPOSE-UNCHECKED-FILE` (fail closed). The selftest lowers that bound through a hook that needs both `PARITY_SELFTEST=1` and `PARITY_SELFTEST_HUGE_CAP=<bytes>` and can only make the check stricter (more files refused unread, the finding printing the bound that applied), never skip a file. A FIFO, socket or device is NOT skipped: it is reported as
  `COMPOSE-UNREADABLE-FILE` (not read, so no hang). Limits: other differences between PyYAML and compose's parser
  (`%TAG` directives, scalars that start with a reserved indicator, `{{ }}`) are NOT covered by this check. A document with
  a `services` mapping (or null) or a top-level `include` is compose-shaped: it may not define a service the overlay
  defines (`BASE-EXPORTER`, whatever the file is called), and must be one of `compose.yml`, `compose.timescale.yml`,
  `compose.observability.yml` at those exact paths (else `COMPOSE-UNKNOWN-FILE`). YAML that is not compose-shaped
  (the Prometheus alert rules and their tests) is left alone. A link to a directory is `COMPOSE-SYMLINK-DIR` (the
  walk does not enter it: put the files under `db/` or remove the link); a link to a file is judged by its target's
  content, and a finding names the target; a dangling link is refused. Compose-named files outside the list, the
  auto-merged names (`compose.override.y[a]ml`, `docker-compose*.y[a]ml`, `compose.yaml`) and a compose-named link
  that is not a regular file are refused by name as well.
  The documented commands are a LINT, not the guarantee: `COMPOSE-DOC-FILE` refuses the spellings it knows in every
  `*.md` under `db/`, this README, the compose files' comments and the two container scripts: more than three `-f`
  pairs or a `-f` file off the list, `--file`, `-fFILE`, `--profile`, `--project-directory`, `--env-file`, `-p`, a
  path or `./` before a file name, the compose environment variables, `docker-compose`/`podman`/`nerdctl`, and any
  global docker flag between `docker` and `compose` (write `docker compose` with no global flags). It cannot read
  variables, command substitution, `"$@"`, or a command wrapped over a plain newline (only a `\` continuation is
  joined). Two costs for a doc author: write `logs --follow`, not `logs -f`; and a `-f`/`-p`/`--file` that belongs to
  an inner command (`exec db psql -f x.sql`, `run -p 9187:9187`) is refused too, so put such commands in a script,
  not in a documented compose line. `db-scrape-test.sh` and `db-bootstrap-test.sh` are check scripts whose edits are
  out of the trust model: the check keeps their two command constructions and their `-f "$dbdir/..."` files as a
  lint, but their own file lists are not a guarantee surface.
- `db/observability/required-metrics.txt` - the contract: names a scrape must contain, each with its reason.
  A name no alert uses must say `dashboard-only`.
- `db/observability/external-metrics.txt` - series an alert uses that the exporter does not produce: today only
  `postgres_backup_last_success_timestamp_seconds`, which `bootstrap/backup.sh` writes (mode `0644`) into the operator's
  textfile collector directory. The scrape test cannot require it, so `parity-check.sh` requires instead that an alert uses
  every name listed here and that `bootstrap/backup.sh`, once it exists, names it outside a comment (while the file is
  absent, or missing from `bootstrap/backup.sh`, the check FAILs with `EXTERNAL-WRITER`).
- `db/observability/alerts/postgres.rules.yml` + `postgres.rules.test.yml` - 14 alerts (availability, exporter absent, collector
  failure, connections, xid wraparound x2, dead tuples, long transactions, deadlocks,
  checkpoints, temp files, WAL size, backup stale, backup stamp absent), each with severity, summary, description and a `runbook` annotation that
  points at a heading of `db/observability/RUNBOOK.md`; each has a firing and a non-firing `promtool` case.
- There is deliberately NO replication-lag alert. This module ships one server and no standby: `pg_hba.conf` rejects every
  replication connection and every role is `NOREPLICATION`, so a lag alert could never fire and would only be false
  assurance (the series is 0 on a primary). When a standby is added, add back an alert on `pg_replication_lag_seconds`
  (the exporter's `replication` collector emits it) in the same change: put the name in `required-metrics.txt`, write a
  firing and a quiet promtool case and a RUNBOOK section, and open replication in `pg_hba.conf` for the standby's role only.
- `bash db/observability/parity-check.sh` - offline, hermetic, python3 + PyYAML (exit 2 without it). Red when
  an alert uses a metric outside the contract, a required metric is orphaned, an alert lacks a firing or a
  non-firing test, severity/summary/description/runbook, or a runbook anchor; and when the overlay is not
  digest-pinned (or differs from the lock), not read-only / `cap_drop: [ALL]` / `no-new-privileges` / non-root,
  publishes a port, carries a password in the environment or URI, lacks a healthcheck, a needed collector or
  resource limits, has anything but exactly one `sslmode=verify-full` and one `sslrootcert`, or mounts the
  certificate read-write. The exporter's command, variables, entrypoint and mounts must lie within
  `db/observability/exporter-allowlist.txt` (an ALLOW-list, one entry per line with its reason): any other flag
  (`--datasource.uri`, `--config.file`, ...), variable (`DATA_SOURCE_URI_FILE`, `DATA_SOURCE_NAME`, `PG*`), an
  overridden entrypoint or an extra mount is red. Variables are pinned as exact `NAME=VALUE` pairs (no value is a
  slot: `exporter.env` is a literal), mounts as `source destination` pairs, and the monitor secret's file in
  `compose.yml` is pinned too. What compose could take from anywhere but the overlay is refused, and only this:
  in the overlay, a `$` (also `$$`) in the exporter's command, environment, `env_file` (path and contents), volumes, secrets,
  entrypoint, image or user (`OVERLAY-INTERPOLATION`), `extends`, a top-level `include`, any top-level key but `services`, a second service, and `extra_hosts` / `dns` /
  `links` / `network_mode` / `networks` on the exporter (`OVERLAY-NETWORK`), which could re-point the name `db`; in EVERY other compose file of `db/` (`compose.yml`, `compose.timescale.yml`, any compose-named file), ANY `exporter` service (even `{}`), an `extends`
  aimed at the overlay and an `include` (`BASE-EXPORTER`, naming the file: compose merges a service key by key across files, so the
  exporter is defined in the overlay alone); in `db/`, a `.env` (`OVERLAY-DOTENV`) and the files compose merges or
  picks up by itself (`compose.override.y[a]ml`, `docker-compose[.override].y[a]ml`, `compose.yaml`:
  `OVERLAY-OVERRIDE-FILE`). The connection URI is floored apart from the allow-list: host `db`, port 5432, a plain
  database name and only `sslmode=verify-full` and `sslrootcert=/tls/server.crt` (`OVERLAY-URI`). It REFUSES (never guesses) a `__name__` matcher, a nameless
  selector, an unknown function, a keyword where an operand belongs (a series named `offset`), a `query`
  template in an annotation and any `record:` rule, understands subqueries `[5m:1m]`, and runs `promtool check rules` when promtool is on PATH. `make db-test`
  runs it first. Thresholds marked TUNABLE (temp files, WAL size) are starting points; see the runbook.
- `bash scripts/db-scrape-test.sh [--mutate revoke-monitor] [--promtool]` - NEEDS DOCKER, not run by the
  selftest. Starts `db` + `exporter` as project `dbscrape-<pid>` with a 60 s budget (`DB_SCRAPE_BUDGET_S`),
  scrapes from the db container, and asserts `pg_up 1`, no failing collector, every required metric present,
  the port not on the host, that `app_monitor` is not superuser and cannot create or insert, that the RUNNING
  exporter's `DATA_SOURCE_URI` (docker inspect; only the `sslmode`/`sslrootcert` parameters are read) has
  exactly one `sslmode=verify-full` and a `sslrootcert`, that its session is encrypted (`pg_stat_ssl`), and that
  the RUNNING exporter's command, entrypoint, variables (exact `NAME=VALUE`; only names are ever printed) and mount destinations are within
  the same `exporter-allowlist.txt` (`exporter-args-allowlisted`, `exporter-env-allowlisted`,
  `exporter-mounts-expected`; one `docker inspect`).
  Exit 0 pass, 1 a failed assertion, 2 nothing could be asserted, 3 and 4 only with `--mutate`.
  `--mutate revoke-monitor` revokes `pg_monitor` first and exits 1 only when the failures are the ones the revoke
  explains (wal/database collector, `pg_wal_size_bytes`); any other failure is exit 3; exit 4 means the mutation
  survived. `--promtool` also runs `promtool test rules` in the pinned Prometheus image (no network, read-only).
  Torn down with `down -v` of its own project on every exit path.
  The real scrape runs `compose.yml` + `compose.observability.yml` only. The documented Timescale combination
  (`compose.yml` + `compose.timescale.yml` + the overlay) is held by `parity-check.sh` alone (the closed list, and
  no other file may touch the exporter); no second real-container variant runs, because it would double the CI time.
- `bash scripts/tests/db-observability-selftest.sh` - hermetic selftest and mutation proof of all of the above
  (fake `docker`); runs `promtool test rules` locally when a `promtool` is on PATH, else prints a SKIP. Every
  mutant is paired with an unmutated control that must be green first, else `its control is not green`; a mutant
  that dies of a shell error (`unbound variable`, `command not found`, a signal) is reported as crashed, not RED.

Not proven offline: that the exporter image really emits the names in `required-metrics.txt` (several are marked
UNVERIFIED there), that its busybox has `wget` for the healthcheck, and that the `DATA_SOURCE_*` variables work
as written in v0.21.1. The scrape test is that proof; run it after every exporter bump. The `image-env`,
`entrypoint` and `mount` entries of `exporter-allowlist.txt` passed on real v0.21.1 containers in the third
review (2026-11-28); a mismatch on a later image prints the real name or destination, and the entry is corrected
deliberately.

## Bumping the pair

1. Edit `db/image.lock` (tags, index and per-platform digests, versions).
2. `bash scripts/db-pin-verify-live.sh --pull` - the lock's runtime facts against the real images.
3. Update `verified_utc`; `bash scripts/db-pin-check.sh` must print OK.
4. Then change the compose files / Dockerfiles to the same `tag@digest`
   (`db-pin-check.sh <lock> --compose <file>` compares them with the lock).

## What is and is not proven

- The runtime facts in the lock (server version, data directory, extension version) were observed on
  **linux/arm64 only**; linux/amd64 was not run. Re-verify on the deployment platform with the live script.
- Both images are **Alpine (musl)**. Moving data to a glibc image (Debian tags) changes collation behaviour
  and needs a reindex; that is a known limitation and is not solved here.
- The offline gate proves the lock is self-consistent and that compose files match it. Only the live script
  compares the lock with the real images, and it is a step a human runs.
- `make gates` passes both compose files (`db/compose.yml`, `db/compose.timescale.yml`) to `db-pin-check.sh`
  together with the lock, so a compose image that drifts from the lock is red offline.
- The conf and lint checks are text checks. That `auto_explain.so` ships in both pinned images, that the server
  starts with it, that no plan is logged by default, that a superuser session can turn it on, and that the plan then
  shows the bound value (asserted, so the claim stays true) are proven only by the CI `db` job
  (`db-bootstrap-test.sh`, both legs); the lint reads text, not a database.
- The bootstrap test (above) is what proves the compose stack itself starts and behaves. Its linux/amd64
  result on the current head has not been observed (see CI).
