# db-mysql

A single MariaDB node you can run today, with the production habits already in place: TLS required, four
least-privilege accounts, forward-only migrations with a checksum ledger, a query-plan gate, an exporter, alert
rules with tests, and a runbook. Every image is pinned by digest in `image.lock`.

**Engine and licence.** The module id is `db-mysql` because the wire protocol and the SQL dialect are MySQL's, but
the server it runs is **MariaDB Server** (current long-term-support line, 12.3), licensed GPL-2.0: open source, no
vendor account. Clients are the usual MySQL drivers; command-line tools are the `mariadb*` ones.

## Differences an application developer will meet (checked against MariaDB's documentation)
- `JSON` is an alias of `LONGTEXT` (collation `utf8mb4_bin`) plus an automatic `JSON_VALID` check. The text is stored
  verbatim, not in a binary form, and JSON strings compare as ordinary strings. Do not assume MySQL's binary-JSON behaviour.
- Sequences exist: `CREATE SEQUENCE s; SELECT NEXTVAL(s);` or `NEXT VALUE FOR s`.
- `INSERT ... RETURNING`, `REPLACE ... RETURNING` and `DELETE ... RETURNING` return the affected rows.
- System-versioned tables: `CREATE TABLE ... WITH SYSTEM VERSIONING`, history read with `FOR SYSTEM_TIME AS OF`.
- Plans: `EXPLAIN FORMAT=JSON` has its own shape (`query_block`, `nested_loop`, `table.access_type`); the gate in
  `gates/plan_check.py` reads that shape, not MySQL's.

## What you get
`compose.yml` (server + one-shot bootstrap job), `compose.observability.yml` (exporter), `conf/10-hardening.cnf`,
`bootstrap/` (TLS material for dev, roles, migration runner), `migrations/` (sample orders domain and its indexes),
`queries/` + `gates/` (the hot queries and their expected plans), `observability/` (metrics contract, alerts, rule tests,
runbook). `scripts/mysql-check.sh` is the hermetic gate, `scripts/mysql-live.sh` the Docker proof, and `scripts/tests/mysql-live-mutants.sh` (manual lane, `make test-mutants`, not in CI) breaks a copy five ways and asserts the live proof turns red each time.

## Run
```
bash bootstrap/tls-init.sh secrets        # dev only: CA, server certificate, random passwords (dir 0700, files 0400, git-ignored)
bash bootstrap/dc.sh up -d --wait mysql && bash bootstrap/dc.sh run --rm bootstrap
bash bootstrap/dc.sh --obs up -d exporter
make check-fast verify                    # hermetic gate + selftest + promtool
make test                                 # the live proof (needs Docker): accounts, TLS, runner, plan gate, backup drill, exporter
```
The server publishes `127.0.0.1:<random>` unless `MYSQL_PORT` is set; `bash bootstrap/dc.sh port mysql 3306` shows it.
Operator shell as root over the socket (no password on argv or in the environment):
`bash bootstrap/dc.sh exec mysql bash /bootstrap/sql.sh -e 'SHOW DATABASES'`.

## Secrets: who can read what
`tls-init.sh` writes the directory 0700 and every file 0400, owned by you. Nothing is ever world-readable (the check refuses
a world-readable `chmod` in the module). `bootstrap/lib.sh` `mk_cnf` is the ONE writer of client option files (the check runs it and inspects the output: mode 0600, `ssl-ca`, `ssl-verify-server-cert`, escaped password). A bind-mounted compose file secret keeps its host owner and mode inside the container.
- Docker Desktop (macOS, Windows): the file sharing layer lets the container user read a file that is 0400 and yours. Verified live
  with the server user (uid 999).
- Linux host: the container user is not you, so a 0400 file you own is unreadable. Give each file to the uid that reads it:
  `sudo chown 999:999 secrets/*` then `sudo chown 65534:65534 secrets/exporter_cnf`, keep mode 0400. The CA is public, so
  the exporter may be given its own copy instead of sharing ownership. Never loosen the mode to make a read work.
- Production: use your secret manager and mount per service; this directory is a development convenience.

## Role model
| account | privileges | for | statement limit |
|---|---|---|---|
| `app_migrator` | CREATE, ALTER, DROP, INDEX, REFERENCES, SELECT, INSERT, UPDATE on `app.*` | the migration job only | 3600 s |
| `app_rw` | SELECT, INSERT, UPDATE, DELETE on `app.*` | the service | 30 s |
| `app_ro` | SELECT on `app.*` | reports | 60 s |
| `app_ledger` | SELECT, INSERT, UPDATE on the ONE table `app_meta.schema_migrations` | the migration runner's ledger writes (never migration SQL) | none (holds the migration lock) |
| `monitor` | PROCESS, REPLICATION CLIENT, SLAVE MONITOR on `*.*`; SELECT on `performance_schema.*` | the exporter | 10 s |
| `backup` (`@localhost`, socket only) | RELOAD, PROCESS, LOCK TABLES, BINLOG MONITOR on `*.*` | `mariadb-backup` (the documented minimum) | none |

Statement time limit: `app_migrator` 3600 s, `app_ro` 60 s, `app_rw` 30 s, `monitor` 10 s; `app_ledger` and `backup` have none. `app_ledger` holds the
migration lock with `GET_LOCK` + `SLEEP(3600)`, so a limit would cut the SLEEP and release the lock mid-run; `mariadb-backup` holds long statements.
The value is the per-account DEFAULT of `max_statement_time` (`ALTER USER ... WITH MAX_STATEMENT_TIME <s>`), not a hard wall: a client can set its own
session value, it does not apply to replication threads, and a statement stops at the next check point, not exactly at the limit. This is the engine's
documented behaviour (knowledge base, "Aborting statements": "can be set globally or per session"; "Replicas are not affected"; "the abortion is not immediate"), not exercised by the live drill. `scripts/mysql-check.sh` (ROLE) pins each value
and refuses a limit on `app_ledger`.
Backup freshness: after a good `--prepare`, `backup.sh` writes `backups/backup_last_success.prom` (`mysql_backup_last_success_timestamp_seconds`) for the
operator's node_exporter textfile collector (mysqld_exporter cannot read files); alerts `MysqlBackupStale` (> 25 h) and `MysqlBackupMetricAbsent`.

No application account has SUPER, FILE, GRANT OPTION or ALL. `root` exists only for the unix socket inside the
server container (the image's network `root@%` is dropped by `10-roles.sql`). The ledger is in its OWN schema (`app_meta`) and only `app_ledger` can write it; `app_migrator` and `app_rw` have no privilege there, so a migration file cannot forge, edit or drop the ledger (the server refuses; live-tested). Root can repair it.
`conf/settings.table` is the allowlist of server options: the check refuses any option that is not a row (so `loose-`, `skip-`, `enable-` and abbreviated spellings cannot slip through), and the live run reads every row back from the running server. The check parses every GRANT in every SQL file and enforces this table exactly; passwords are never in a file: `init.sh`
escapes each secret and `10-roles.sql` applies it with `QUOTE()` inside a prepared `ALTER USER`.

## Migrations
`bootstrap/migrate.sh` is the whole runner. Each file is ONE statement and idempotent (`CREATE ... IF NOT EXISTS`, `DROP ... IF EXISTS`):
DDL commits implicitly, so a migration cannot be atomic, and one statement makes "half done" mean "not done". The runner refuses a file
with a second statement, a `DELIMITER` line, or a `;` inside a string literal (it counts semicolons; it does not parse SQL). It holds
`GET_LOCK('schema_migrations')` for the run, so two migrators queue instead of racing: the second waits `MIGRATE_LOCK_WAIT` seconds (default 60) and then exits 75 with `REFUSE: lock: another migration is running (waited Ns)`; run it again later. "Both exit 0" holds only when the first run is shorter than that wait. Migration files may only be tables, indexes and data statements: no routines, triggers, events, views or definers (they would run with the definer's rights), and no mention of the ledger. It writes a ledger row `started` before a file and
`applied` after (as `app_ledger`, while the file itself runs as `app_migrator`): a row left `started` stops every later run with a message naming the file and the fix (inspect, make the file safe to
re-run, `DELETE FROM app_meta.schema_migrations WHERE version = N` as root through `bootstrap/sql.sh`, run again). It refuses a gap, a duplicate, an out-of-order file and a changed checksum.

## Migration lint (`scripts/mysql_migration_lint.py`)
A service that adopts this module writes migrations of its own, usually with more than one statement per file (the module's own sample keeps the one-statement rule above). The lint reads them
as a TOKEN stream, not as text: backtick identifiers, `'...'` and `"..."` strings (backslash escapes and doubled quotes), `#`, `-- ` and `/* */` comments and the client's `DELIMITER` command are
handled before any rule looks, so a comment marker inside a string cannot hide a statement and a keyword inside a comment or a quoted name cannot trigger one. `mysql-check.sh` runs it over `mysql/migrations/`
(rule `MIGRATION-LINT`); a service's gate runs it over its own directory and must NOT pass `--allow-empty`. Zero files scanned is a failure. A finding is silenced for exactly one statement by
`-- ddl-lint: allow <RULE> <reason of 10+ characters>` (an unknown rule, a short reason and an UNUSED suppression are findings of their own; an `allow` naming an UNSUPPRESSIBLE rule, below, is a `BAD-SUPPRESSION` finding and waives nothing); every suppression that silenced something is printed and counted in the last line. Every rule has one bad and one good fixture in `scripts/tests/mysql-ddl-lint-fixtures/`, plus
mutants of the lint itself, all counted by `mysql-selftest.sh`.

| rule | what it refuses | why (MariaDB 12.3.3, seen unless marked documented) |
|---|---|---|
| `ALGORITHM-MISSING` / `LOCK-MISSING` / `ALGORITHM-COPY` | `ALTER TABLE` and `CREATE INDEX` on an existing table without `ALGORITHM=INSTANT\|INPLACE\|NOCOPY` and `LOCK=NONE\|SHARED`; `ALGORITHM=COPY`; the `DROP INDEX` statement (on MariaDB 12.3.3 it takes neither clause: five spellings, spaced or comma-separated, one clause or both, all error 1064; MySQL 8 documents the clause, MariaDB does not accept it) | with an explicit algorithm the server REFUSES (error 1846) what it cannot do online; without one it runs the same change as a table copy |
| `ADD-COLUMN-NOT-NULL-NO-DEFAULT` | `ADD COLUMN ... NOT NULL` with no `DEFAULT` on an existing table | it succeeds and writes `0` / `''` into every row; PostgreSQL would refuse |
| `COLUMN-TYPE-CHANGE` | `MODIFY` / `CHANGE COLUMN` | `ALGORITHM=INSTANT` and `INPLACE` both fail with 1846 "Cannot change column type"; the default path copies the table (stage it: add, backfill, switch, drop later) |
| `DROP-WITHOUT-ACK`, `TRUNCATE-WITHOUT-ACK`, `RENAME-WITHOUT-ACK` | `DROP TABLE/DATABASE/SCHEMA/COLUMN`, `TRUNCATE`, `RENAME TABLE` | data loss or a name the running application still uses; `ROLLBACK` after `TRUNCATE` left the table empty |
| `DDL-IN-TRANSACTION`, `DDL-WITH-DATA` | DDL between `START TRANSACTION` and `COMMIT`; DDL and data changes (on tables not created in the file) in one file | DDL commits implicitly: the `INSERT` before an `ALTER` survived `ROLLBACK`; a failing data step leaves the DDL applied |
| `FK-ADD-COPIES`, `FK-ADD-UNVALIDATED` | `ADD FOREIGN KEY` on an existing table with `foreign_key_checks` on; with it off and no orphan-count step (`SELECT COUNT(*) ... LEFT JOIN ... IS NULL` or `NOT EXISTS`) on that table earlier in the file | `ALGORITHM=INPLACE` fails: "Adding foreign keys needs foreign_key_checks=OFF"; with the checks off the key was added over an existing orphan row and nothing complained (the orphan count stayed 1) |
| `ALTER-IGNORE`, `UNRECOGNISED-ALTER`, `UNRECOGNISED-STATEMENT` | `ALTER IGNORE TABLE`; an ALTER specification or a statement kind the lint does not know (`FORCE`, `PARTITION BY`, `CALL`, `PREPARE`, `ALTER VIEW` ...) | the lint FAILS CLOSED: what it cannot read is refused, and the refusal cannot be acknowledged by a comment (UNSUPPRESSIBLE). `ALTER IGNORE ... ADD UNIQUE ... ALGORITHM=COPY` deleted a duplicate row without an error; with `INPLACE` the server refuses it (1846); `ALTER TABLE t FORCE, ALGORITHM=INPLACE` rebuilt the table without complaint |
| `OPTIMIZE-TABLE`, `CREATE-TABLE-AS-SELECT`, `INSERT-SELECT-UNBOUNDED`, `UNIQUE-ADD-ON-POPULATED` | `OPTIMIZE TABLE`; `CREATE TABLE ... SELECT`; `INSERT ... SELECT` with no `WHERE`/`LIMIT`; a `UNIQUE` index or key added to an existing table | `OPTIMIZE` printed "recreate + analyze instead"; a unique add over duplicates failed with 1062 only after the build (`ALTER IGNORE` is the dangerous way out) |
| `ENGINE-CHARSET-CHANGE` | `ENGINE=`, `CONVERT TO CHARACTER SET`, `DEFAULT CHARSET/COLLATE`, `ALTER DATABASE ... CHARACTER SET/COLLATE` | a rebuild, or comparisons that silently change |
| `ACCOUNT-STATEMENT`, `SET-GLOBAL`, `FILE-ACCESS` | grants, users, roles, `SET GLOBAL/PERSIST`, `LOAD DATA`, `INTO OUTFILE`, `LOAD_FILE()` | accounts belong to `bootstrap/10-roles.sql`; a migration must not change the server or touch its files |
| `DEFINER-OBJECT` | `DEFINER=`; `CREATE VIEW/PROCEDURE/FUNCTION` without `SQL SECURITY INVOKER`; `CREATE TRIGGER/EVENT` | they run with the definer's rights, not the caller's (documented) |
| `UNBOUNDED-DML` | `UPDATE` / `DELETE` with neither `WHERE` nor `LIMIT` on a table not created in the file | one statement, every row, one transaction |
| `EXEC-COMMENT` | `/*! ... */` and `/*M! ... */` | the server RUNS the content: `/*! CREATE TABLE ... */` and `/*M! ... */` created tables. `/*!50700 ... */` did NOT run on 12.3.3 (MySQL-numbered versions are ignored), which is why the lint never relies on the number: it reads the content as code and flags the form |
| `DDL-NO-LOCK-WAIT-TIMEOUT` | DDL on an existing table with no `SET [SESSION] lock_wait_timeout = N` (1..300) before it | the default is 86400 s: the DDL queues behind any long transaction for a day and every later query queues behind it. This module sets `lock_wait_timeout = 10` in `conf/10-hardening.cnf` (a pinned row of `settings.table`), and its check hands that value to the lint (`--server-lock-wait-timeout=10`); a service whose server does not bound it must `SET SESSION lock_wait_timeout` in the file |

The short server-wide `lock_wait_timeout = 10` has two costs (reasoned from what the setting means, not measured here): any session that queues behind the metadata lock of a running schema change gives up with a lock-wait error after 10 s instead of waiting, so a busy application sees fast errors during a migration; and an online alteration that has done its work can still fail at its final lock upgrade if that lock is not granted within 10 s, after the time it spent. Both are why a migration is run in a quiet window and retried, not why the setting should be long.
Limits of two heuristics: the foreign-key orphan-count step is recognised by shape (a `SELECT COUNT` with `NOT EXISTS` or `LEFT JOIN ... IS NULL`, the table in a `FROM`/`JOIN`, every foreign-key column named somewhere in it); it does not check that the column is in the predicate or that anyone acts on the count. `DO` is not on the statement allow list (`DO SLEEP(...)` is refused).

The server's lock-wait bound is read by ONE parser (`scripts/mysql_cnf.py`), shared by `mysql-check.sh` (the CONF rule) and the lint: sections are lower-cased and only `[mysqld]` / `[server]` count, `-` and `_` are one spelling, `loose-` is read as the option, the last assignment wins and two different assignments are refused, and any `!include` line is refused (the included file cannot be seen).
Differential against the pinned `mariadb` client (statements each side saw, same inputs): they agree on `#`, `-- ` (and `--x`, which is not a comment), block comments (not nested), backslash escapes in strings, quoted identifiers, `DELIMITER` (indented, any case, a custom delimiter, and a mid-line `DELIMITER`, which the client ignores too). They also agree on the client's own command words: of the 25 listed by the pinned client's `help` (`?`, charset, clear, connect, delimiter, edit, ego, exit, go, help, nopager, notee, nowarning, pager, print, prompt, quit, costs, rehash, sandbox, source, status, system, tee, use, warnings) all were run for real (the short forms `\?`, `\h`, `\g`, `\!`, `\u`, `\C`, `\.`, `\x` are backslash commands: the backslash rule refuses them, one selftest case each): 22 are commands followed by a separate statement (`use mysql` then `DROP TABLE user;` runs the DROP in another database), `exit`/`quit` end the run and `connect` reconnects; every one at the start of a statement is refused (CLIENT-COMMAND, `USE` is no longer an allowed statement; `?` was missing from the lint's list until this change and is there now, together with `resetconnection` and `query_attributes` of newer clients: those two are NOT in the pinned client's list of 25 and were not run here). They DISAGREED on four inputs, now refused or split like the client: a `;` inside `/*! ... */` (the client splits there; so does the lint now), an unterminated `/*` or `/*!` (UNTERMINATED-COMMENT), a backslash command (`\g` ends a statement, `\!` ran a shell command: CLIENT-COMMAND), and `SET sql_mode` with `NO_BACKSLASH_ESCAPES` (the client then reads `'a\'; SELECT 2;` as two statements: SQL-MODE-CHANGE). SQL-MODE-CHANGE reads the NAME of every variable a `SET` assigns (word and quoted-identifier tokens, lower-cased, `@@`, `session.`/`local.`/`global.`/`persist.`, scope keywords and backticks removed; every item of a comma list; `SET STATEMENT ... FOR`; a `@@var := x` anywhere) and refuses `sql_mode`, `character_set_client`, `character_set_connection`, `character_set_results`, `collation_connection`, `SET NAMES`, `SET CHARACTER SET` and `SET CHARSET`; a `SET` whose assigned name it cannot read is refused too. Unknown without more servers: a client older or newer than the pinned one, `--init-command` / `--execute` runners, and a server-wide `sql_mode` (the module's CONF rule pins it without `NO_BACKSLASH_ESCAPES`).

Other differences the lint's design rests on (seen): `--1` is not a comment (`SELECT 1 --1` is `1 - -1`); `-- ` needs a following blank; `#` is a comment; a backslash escapes a quote inside a string.
Documentation read for the rules (not copied): MariaDB Knowledge Base pages "ALTER TABLE", "InnoDB Online DDL Overview", "Statements That Cause an Implicit Commit", "Comment Syntax", "CREATE VIEW", "Stored Routine Privileges",
"Foreign Keys", and the `lock_wait_timeout` entry of "Server System Variables". What the lint cannot see: what a prepared statement or a called routine runs (`PREPARE`, `EXECUTE` and `CALL` are refused as unknown statements, so the file cannot hide one, but their content is never read), expressions inside a routine body (`RETURN expr`, conditions), a `sql_mode` set outside the file (server-wide or by an `--init-command` runner; a `SET` of it IN the file is refused as `SQL-MODE-CHANGE`), that a table is big or busy, and a statement split across files. The lint is a net, not a proof: it refuses the known-dangerous forms, it does not certify the rest.

## Query plans
`gates/plan_check.py` runs `EXPLAIN FORMAT=JSON` for each query in `queries/` and walks the whole plan: every table must be read through an
index (no `ALL`), no filesort unless the expectation allows it, the expected table must use the expected index, and the sum of the
`rows` values must stay under `max_rows`. `rows` is the optimizer's ESTIMATE from table statistics, not a count: run `ANALYZE TABLE` (the live
lane does) and treat the bound as a smoke alarm, not a measurement.

## Backup and restore
The server is the one that stays up: both tools below run against a RUNNING server. Nothing here puts a password on argv.

Hot physical backup, the `backup` service (profile `backup`): `mariadb-backup --backup` then `--prepare`, as the `backup` account over the socket:
```
mkdir -p backups                          # (Linux: sudo chown 999:999 backups); or set BACKUP_HOST_DIR to any directory you own
bash bootstrap/dc.sh run --rm backup            # writes a prepared copy to ./backups/full
```
Restore into an EMPTY data directory (a new volume, with the server for it stopped or not yet started), then fix nothing by hand:
```
mariadb-backup --copy-back --target-dir=/backup/full --datadir=/var/lib/mysql   # run as the mysql user, then start the server on that volume
```
Logical dump, consistent snapshot without table locks on InnoDB, good for small data and for moving between lines:
```
bash bootstrap/dc.sh exec mysql bash /bootstrap/sql.sh mariadb-dump --single-transaction --routines --events --triggers app > app.sql
```
Point in time: restore the full backup, then replay `mariadb-binlog` files from the recorded position to the wanted moment.

**Restore drill** (do it before you need it, on a schedule). `scripts/mysql-live.sh` runs one end to end: backup the live server with
`mariadb-backup`, `--copy-back` into a second throwaway volume, start a second server on it, compare `COUNT(*)` and `CHECKSUM TABLE` of every table
with the original; then load a `mariadb-dump --single-transaction` dump into a scratch schema of that second server and compare again; everything it created is removed.
A backup that was never restored is a hope, not a backup.

## Upgrade path
Stay on one LTS line. Patch: bump `image.lock` and the compose digests together (the check refuses a mismatch), take a backup, `bash bootstrap/dc.sh up -d`.
`MARIADB_AUTO_UPGRADE=1` is set in `compose.yml`: without it the image only logs that it skipped the system-table upgrade
(the entrypoint says so); with it the entrypoint runs `mariadb-upgrade` when the data directory was written by another version. Major line:
restore the previous backup into a scratch server of the new line, run the live proof and the plan gate there, then switch. No downgrade after
the data directory was upgraded: the rollback is the backup.

## Logs
The slow log is written to a 128 MB tmpfs (`/var/log/mysql`): it cannot fill the data disk and is lost on restart; when it is full the
server keeps running and stops logging. Ship it if you need history. The binary log is on the data disk, expires after 7 days, and
`MysqlBinlogSizeHigh` alerts on its size. The exporter does not expose the slow log size: that gap is covered by the cap.

## Not covered
Replication, Galera and failover (this is one node; the binary log is on so a replica can be added); connection pooling
beyond the client-side pool rule in `CLIENT.md` (add a proxy only when connections, not queries, are the limit);
encryption at rest and certificate rotation in production; the dashboards.

## Files compose and the server read (all controlled)

Compose merges `compose.override.yml`, takes `compose.yaml` over `compose.yml`, loads `.env` and honours `COMPOSE_FILE`, `COMPOSE_PROFILES` and `COMPOSE_PROJECT_NAME`.
This module closes each door: every `docker compose` call goes through `dc` in `bootstrap/lib.sh` (operators: `bash bootstrap/dc.sh ...`), which names the
two compose files with `-f`, passes `--env-file /dev/null` and drops every `COMPOSE_*` variable of the caller. The check refuses a bare `docker compose` anywhere
else, RUNS `dc` against a fake `docker` under a hostile environment, and the live run diffs `config` output with a hostile `.env`, an override file and `COMPOSE_*` exported.
The check also holds an allowlist of the unit's directory listing (any file under `mysql/` that is not expected fails, with a sharper message for `*compose*`, `.env*`,
`*.cnf`, `*.yml`; symlinks are refused): the top-level docs, `Makefile`, `compose*.yml`, `image.lock`; `bootstrap/` (the nine scripts and two SQL files named in the check);
`conf/` (`10-hardening.cnf`, `settings.table`); `gates/` (`plan_check.py`, `expect/*.json`, `negative/*`); `migrations/NNNN_name.sql` and its README; `observability/`
(RUNBOOK, locks, metrics list, the two rule files); `queries/*.sql`; `secrets/` (README, `.gitignore`, `*.example`, and runtime `mysql_<role>_password`, CA, server cert and key,
`exporter_cnf`, which must be mode 0400/0600); `backups/` holds only its `.gitignore` and `README.md` in a checkout: the check REFUSES anything else there, because `mariadb-backup --prepare` reads `backup-my.cnf` from its target directory. Run the backup drill with `BACKUP_HOST_DIR` outside the unit directory, or delete the backup before running the check.

The server (pinned image, `mariadbd --help --verbose`) reads option files in this order: `/etc/my.cnf`, `/etc/mysql/my.cnf`, `~/.my.cnf` (with `HOME=/tmp`, an empty tmpfs), and
the groups `mysqld server mysqld-12.3 mariadb mariadb-12.3 mariadb-12 mariadbd mariadbd-12.3 mariadbd-12 client-server galera`. The image's own `/etc/mysql/my.cnf` includes `conf.d/`, where this module
mounts exactly one file. Control comes from the allowlist of mount targets per service (the check compares each service's `volumes` and `tmpfs` with an exact list: nothing can be bound onto
`/tmp/.my.cnf`, `/etc/my.cnf`, `conf.d` or `docker-entrypoint-initdb.d`), and the live run reads every `conf/settings.table` row back from the running server. `--no-defaults` is not used: it would
also drop the module's own file.

`conf/settings.table` is pinned as a whole: the check holds the sha256 of its normalised rows (`TABLE_SHA`), so changing any row means changing that pin in the same diff, on top of the per-row rules.

Known limit: `GET_LOCK` names are global and unprivileged in MariaDB, so any account (including `app_rw`) can take `schema_migrations` and stall the migrator. The wait is bounded
(`MIGRATE_LOCK_WAIT`) and the exit-75 message names the holder's connection id (`IS_USED_LOCK`); `SHOW PROCESSLIST` as root shows who it is. There is no redesign for this.

Restore trust: `--prepare` and `--copy-back` read `backup-my.cnf` from the backup directory. `backup.sh` refuses an existing target, so that file is always the one `--backup` just wrote; a backup copied in from elsewhere is untrusted input and its `backup-my.cnf` is not pinned (no `--defaults-file` override is applied; this was not tested). Only restore backups this module produced.

### Which rules a comment can waive

A rule is UNSUPPRESSIBLE when it means (a) the lint could not read the file the way the client and server will (a client command, an unterminated comment or string, a delimiter trick, a setting that changes how the text is lexed, a statement or ALTER specification the lint cannot classify), or (b) the lint's own error. `-- ddl-lint: allow <RULE> ...` naming one of them is a `BAD-SUPPRESSION` finding (itself unsuppressible: naming it is an `UNKNOWN-RULE`) and silences nothing. A rule is suppressible only when the lint fully understood the statement and a human can judge the risk.

| Unsuppressible | Why |
|---|---|
| `CLIENT-COMMAND` | the client runs something other than the text read (`use mysql` then `DROP TABLE user;` is two statements, the lint reads one) |
| `UNTERMINATED-COMMENT`, `UNTERMINATED-LITERAL` | an open `/*`, `/*!`, `'...`, `"...` or `` `... ``: the lint cannot see where the statement ends (the server refuses the buffer, but the lint did not understand the file) |
| `MYSQL-SCHEMA-READ` | DENY BY DEFAULT: ANY statement that names `mysql.<x>` (any case, quoted or not) or, after `SHOW`, the bare schema (`SHOW TABLES FROM mysql`), at top level, in a view, in a routine or trigger body, in a subquery or CTE, whatever its first word (`SET @h = (SELECT ... FROM mysql.user)`, `EXPLAIN`, `DO`, `TABLE`, `VALUES`); and `SHOW GRANTS` / `SHOW CREATE USER` even without naming it (they print account data). The rows (accounts, password hashes) go to the job log or to whoever calls the view or routine, and no migration needs them, so there is no list of exempt statements. One rule everywhere: a suppressible rule for the same read would let a comment approve it in a view while the top level refuses it. Side effect: an alias or column literally named `mysql` and followed by a dot is refused too (rename it). `information_schema`, `performance_schema` and `sys` named by any statement are `SYSTEM-SCHEMA-READ`, suppressible, because reading `information_schema.columns` to check a column exists is a legitimate migration idiom |
| `EVENT-REFUSED` | the scheduler runs an event body later, with the definer's rights, outside any migration review |
| `SQL-MODE-CHANGE` | `sql_mode` / client character set change how the text that follows is split and read; also a `SET` whose assigned name is non-ASCII or unreadable (the server's case folding is not python's: refused, never normalised), and one found in a routine / trigger / event body |
| `UNRECOGNISED-STATEMENT`, `UNRECOGNISED-ALTER` | the lint cannot classify it (`CALL`, `PREPARE`, `ALTER ... FORCE`): it cannot judge what it did not understand |
| `BAD-SUPPRESSION`, `UNKNOWN-RULE`, `NO-REASON`, `UNUSED-SUPPRESSION` | the lint's own errors about a suppression comment; none can be named by an `allow` |

Suppressible (with a reason of 10+ characters, listed and counted): `ALGORITHM-MISSING`, `LOCK-MISSING`, `ALGORITHM-COPY`, `ADD-COLUMN-NOT-NULL-NO-DEFAULT`, `COLUMN-TYPE-CHANGE`, `DROP-WITHOUT-ACK`, `TRUNCATE-WITHOUT-ACK`, `RENAME-WITHOUT-ACK`, `DDL-IN-TRANSACTION`, `DDL-WITH-DATA`, `FK-ADD-COPIES`, `FK-ADD-UNVALIDATED`, `ENGINE-CHARSET-CHANGE`, `ACCOUNT-STATEMENT`, `SET-GLOBAL`, `DEFINER-OBJECT`, `UNBOUNDED-DML`, `EXEC-COMMENT` (the lint reads the content as code, so it understood it), `FILE-ACCESS`, `INTEGRITY-SWITCH-OFF`, `ROUTINE-RUNS-DDL`, `REPLACES-DEFINITION`, `SYSTEM-SCHEMA-READ`, `DDL-NO-LOCK-WAIT-TIMEOUT`, `ALTER-IGNORE`, `OPTIMIZE-TABLE`, `CREATE-TABLE-AS-SELECT`, `INSERT-SELECT-UNBOUNDED`, `UNIQUE-ADD-ON-POPULATED`.

Details of the closed world (all selftest cases, each with a permanent mutation):

- A suppression is a `--` or `#` LINE comment. An `allow` inside a `/* */` block comment waives nothing and is a `BAD-SUPPRESSION` finding.
- `INTEGRITY-SWITCH-OFF` (suppressible): `SET` of `sql_log_bin` (replicas and point-in-time recovery diverge), `unique_checks`, `foreign_key_checks`, `innodb_strict_mode`, `sql_safe_updates` or `autocommit` to `0` / `OFF` / `FALSE`. One form is exempt: `foreign_key_checks = 0` (any spelling the lexing check reads: `@@foreign_key_checks`, `SESSION`, `@@session.`, `OFF`, `FALSE`), then ONLY `ALTER TABLE ... ADD [CONSTRAINT ...] FOREIGN KEY` statements (an `ALGORITHM` / `LOCK` clause is fine; nothing else, not even a suppressed statement), then the restore to `1` in the same file, with an orphan-count step before the switch-off (the documented online FK-add form of `fk_with_orphan_count`; `FK-ADD-UNVALIDATED` judges what each key adds). Anything else is a finding on the switch-off, naming the statement that runs while checks are off.
- `SET STATEMENT v = x FOR <stmt>` is two statements for every rule: the `SET` part and `<stmt>` (recursively; an empty one is `UNRECOGNISED-STATEMENT`). A suppression written before it targets both.
- `BEGIN` followed by anything but `WORK` (`BEGIN NOT ATOMIC`), a labelled block, `IF`, `CASE`, `WHILE`, `LOOP`, `REPEAT` at statement level are `UNRECOGNISED-STATEMENT`.
- `CREATE PROCEDURE / FUNCTION / TRIGGER`. WITH THE TEMPLATE'S OWN GRANTS A MIGRATION CANNOT CREATE ONE: `app_migrator` has no `CREATE ROUTINE` and no `TRIGGER` (and no `EVENT`), so the server refuses these statements. The support below exists for users who widen the role: to create procedures and functions they must add `CREATE ROUTINE` (and `ALTER ROUTINE` to replace or drop one) on `app.*` to `app_migrator`, for triggers `TRIGGER` on `app.*`, in `mysql/bootstrap/10-roles.sql`, knowingly: the boundary then no longer holds those objects and the lint is the only gate. The object KIND is read from its fixed position after `CREATE [OR REPLACE] [DEFINER = acct] [AGGREGATE] ...`, never by looking for a keyword among the first words (a routine named `user` or with a parameter `role` is still a routine). The header goes through its rules (`DEFINER-OBJECT` keeps its meaning: definer rights) and the BODY is split into its statements with the same tokenizer, each going through the SAME per-statement rules and closed world as a top-level statement.
  - LINTED in a body: every statement, exactly as outside (`TRUNCATE`, `DROP`, `GRANT`, an unbounded `DELETE`, `SET sql_mode`, an unknown statement are findings), plus: `ROUTINE-RUNS-DDL` on the DEFINITION when the body holds DDL (a `TEMPORARY` table is session-local and does not count; it is allowed), `SYSTEM-SCHEMA-READ` on any statement (a body statement and a view included) that names `information_schema`, `performance_schema` or `sys` as a schema; `mysql` anywhere is the unsuppressible `MYSQL-SCHEMA-READ`, `FLUSH` (any form but `FLUSH PRIVILEGES`, which is `ACCOUNT-STATEMENT`) as an unknown statement, `PREPARE` / `EXECUTE [IMMEDIATE]` / `CALL` as unknown statements.
  - NOT linted: expressions (`RETURN expr`, `SIGNAL ... SET`, a `FOR` header, the conditions of `IF` / `WHILE` / `CASE`) and what a called routine or a stored function inside an expression does; the control words are body syntax and carry no statement: `BEGIN ... END`, labels, `DECLARE` (a handler's ACTION is linted), `IF / ELSEIF / ELSE`, `CASE / WHEN`, `LOOP`, `WHILE`, `FOR ... DO`, `REPEAT ... UNTIL`, `LEAVE`, `ITERATE`, `RETURN`, `SIGNAL`, `RESIGNAL`, `OPEN`, `FETCH`, `CLOSE`, `GET`. A `THEN` / `DO` ends a condition only outside parentheses and outside a nested `CASE ... END`; a condition that cannot be delimited, a body the lint cannot locate, and any other construct are `UNRECOGNISED-STATEMENT`, unsuppressible. NO token of a body is ever dropped: what the splitter consumed plus what it emitted is checked to be exactly the piece (otherwise the piece is refused whole), and a selftest case checks it on every body fixture.
  - A body statement runs at the call, not in the migration: it adds nothing to the file-level state (DDL / data / lock-wait bookkeeping, a table "created in this file", an orphan-count step, a lock wait, a restore of a switch, an open transaction, `foreign_key_checks` off). Each of those is rolled back after the statement.
  - WHERE SUPPRESSIONS GO: one `allow` = one rule on ONE statement. An allow above the DEFINITION covers only findings of the definition itself (`DEFINER-OBJECT`, `ROUTINE-RUNS-DDL`, `REPLACES-DEFINITION`), never a body statement's. Inside a body the allow is a comment placed directly before the body statement it covers (no token between: an allow before an inner `BEGIN` or `IF` covers nothing and is `UNUSED-SUPPRESSION`) or trailing it on its line; two statements on one line need the allow before the first and cover only it.
  - `CREATE OR REPLACE` (any object) is `REPLACES-DEFINITION`.
- `CREATE EVENT` and `ALTER EVENT` are `EVENT-REFUSED`, unsuppressible: the scheduler runs the body later with the definer's rights, outside any migration review.
- A word with a non-ASCII character never folds into a keyword (`ſET`, `ＵSE`): it is `UNRECOGNISED-STATEMENT` at statement start.

### What this lint is, and is not

It is a REVIEW GATE in front of the migrator account, not a sandbox. The account that applies the migrations is `app_migrator` (`mysql/bootstrap/10-roles.sql`): `CREATE, ALTER, DROP, INDEX, REFERENCES, SELECT, INSERT, UPDATE ON app.*`, no `DELETE`, no `TRIGGER`, no `CREATE ROUTINE` or `EVENT`, no `FILE`, no `SUPER`, no `GRANT OPTION`, no global privilege. Those privileges are the boundary that holds when the lint is wrong; the lint only makes a human see, before the migrator runs, what its privileges would let through. It reads text: prepared statements and dynamic SQL, what a called routine does, expressions, a client older or newer than the pinned one, `--init-command` runners and a server-wide `sql_mode` are outside what it can see (see "WHAT IT CANNOT SEE" in the script header).
