# clickhouse - an analytics column store, hardened, with its gates

ClickHouse server, **Apache-2.0** licence (open source, pinned in `image.lock` by digest). One node in compose, TLS on the native (9440)
and HTTPS (8443) ports, every plaintext port removed, SQL-driven roles, forward-only migrations, a plan gate, a backup/restore drill and
alerts. The live script reads every setting back from the running server.

## What this unit is for - and not for

For: append-heavy event, log, metric and fact data read in aggregates (counts, sums, group-bys over millions of rows), where you want
columnar compression and sparse primary-key pruning. Not for: **OLTP** - row-level `UPDATE`/`DELETE` are asynchronous mutations that
rewrite parts, there are no transactions across statements (DDL is **not transactional** either), no enforced uniqueness or foreign
keys, and a point read of one full row is not its strength. Use the Postgres unit for the system of record and ship events here.

How it differs from the Postgres + TimescaleDB unit: that unit is a row store with MVCC, constraints and transactions, extended with
time-partitioned hypertables and continuous aggregates. This one is a column store: its `ORDER BY` is a sparse primary *index*, not a
constraint; inserts must arrive in big batches; rollups are materialized views that act as insert triggers; and scale-out is replication
and sharding by table engine, not a primary with replicas.

## Layout

`compose.yml` (server, bootstrap job, backup job), `conf/` (`config.d` and `users.d` XML, `settings.table`), `bootstrap/` (roles SQL,
migration runner, TLS init, the one compose wrapper `dc.sh`), `migrations/`, `queries/`, `gates/`, `observability/`, `secrets/`.
The migrations are the schema; the reasoning for the key choices sits in comments on the DDL.

## Quick start

```
bash bootstrap/tls-init.sh /tmp/chsec        # throwaway CA, certificates, passwords (never committed)
export CLICKHOUSE_SECRETS_DIR=/tmp/chsec BACKUP_HOST_DIR=/tmp/chbackups; mkdir -p "$BACKUP_HOST_DIR"
bash bootstrap/dc.sh up -d --wait clickhouse && bash bootstrap/dc.sh run --rm bootstrap
make check-fast      # the hermetic gate (no Docker)       make verify   # + selftest + promtool       make test   # the live run
```

## What a migration may do

A normal file is ONE statement: `CREATE TABLE`, `CREATE MATERIALIZED VIEW ... TO app.x`, or `ALTER TABLE app.x` with `ADD COLUMN`, `ADD INDEX`,
`ADD PROJECTION`, `MATERIALIZE INDEX`, `MATERIALIZE PROJECTION` or `COMMENT COLUMN`. Everything else fails closed in the check and in the runner,
and `app_migrator` holds no privilege for it. Changes that alter or remove data (`MODIFY TTL`, `MODIFY COLUMN`, `DROP PARTITION`) are a marked
`NNNN_name_destructive.sql` with a `-- guard: app.<table>` line. They are refused by default; an operator runs them with
`MIGRATE_ALLOW_DESTRUCTIVE=<version>` and `MIGRATE_EXPECT_ROWS=<current row count>` (the runner counts first and refuses a mismatch), as `ch_admin`.

## No Keeper, on purpose

ClickHouse Keeper (the ZooKeeper replacement) only coordinates `Replicated*MergeTree` tables and `ON CLUSTER` DDL. A single node with
plain `MergeTree` tables needs none, so none runs. With replication you add three Keeper nodes, switch the engines to `ReplicatedMergeTree`,
set `interserver_http_port` with its own TLS (`interserver_https_port`), open the replication-queue alerts in the runbook, and the
`ClickHouseTableReadonly` alert starts to mean something. This unit does not do that.

## Secrets

`bootstrap/tls-init.sh` writes mode-0400 files; the server reads the admin password HASH through `include_from`, jobs read passwords from
`/run/secrets`. On Linux `chown` each file to the uid that reads it (101). Passwords reach the server only as SHA-256 hashes on stdin.
The one administrative account `ch_admin` is limited to loopback; the jobs share the server's network namespace to reach it.

## Backup and restore (restore drill)

Native `BACKUP DATABASE app TO Disk('backups', 'NAME.zip')` as the `backup` account (privileges: `BACKUP` on `app.*` and `WRITE ON DISK`);
the disk `backups` is declared in `config.d/10-hardening.xml` and is the only place a backup may go (`<backups><allowed_disk>`). Restore
elsewhere with `RESTORE DATABASE app AS app_restore FROM Disk('backups', 'NAME.zip')` as `ch_admin`, then compare row counts and a
`sum(sipHash64(...))` checksum. `scripts/clickhouse-live.sh` runs that drill every time. Backups land in `BACKUP_HOST_DIR`; on Linux
`chown` it to 101:101. Freshness: `clickhouse_backup_last_success_timestamp_seconds` from `/metrics/backup`, alert `ClickHouseBackupStale`.
A full backup per run; incremental (`base_backup`) is a one-line change and out of scope. The restore here is a second database on the same
server; restoring on another host needs the archive copied there and the same config.

## Plan gate (and `async_insert`)

`gates/plan_check.py` runs `EXPLAIN json = 1, indexes = 1` per hot query on seeded data and asserts the primary key, the skip index or the
projection prunes granules. `EXPLAIN ESTIMATE` (rows, marks, parts to read) is the quick cost view for a human. Plans on synthetic data can differ
from production plans; the gate proves the index is usable for the query shape.

## Versions measured

ClickHouse 26.8.45.6 (LTS), Docker Desktop; settings names and defaults verified against `system.server_settings`,
`system.settings_profile_elements`, `system.merge_tree_settings` and behaviour probes (see `conf/settings.table`).

### One classifier

What a migration may be is decided by ONE file, `bootstrap/migration_policy.py` (a parsed allowlist over the server's own token rules: whitespace and comments never matter).
`scripts/clickhouse-check.sh` imports it and `bootstrap/migrate.sh` runs it before it connects to anything, so both give one verdict. A destructive
file alters exactly ONE table, equal to its `-- guard:` table, with exactly ONE action. At most one materialized view writes into a table, and none
writes into its own source or into another view's source.

Lexer rules the policy relies on, each read in `src/Parsers/Lexer.cpp` at tag `v26.8.45.6-lts` (the tag `image.lock` pins) and each with a selftest case
that fails without it: `--` starts a line comment (no space needed) and ends at `\n` ONLY; `/* */` nests, an unclosed one is an error; `#`, `#!` and `//`
are NOT comments for the policy: outside a literal they are refused (`P-LEX`), because treating text as a comment is only safe if exactly right (the
server reads `# ` / `#!` / `//` as comments, which was not confirmed on a running server), while refusing is safe however the server lexes: a migration
needs only `--` and `/* */`; every `\r` outside a string or identifier literal is refused (`P-LEX`): files are LF, a CRLF file is refused; `'...'` is a string, `"..."` and backticks are quoted IDENTIFIERS (a doubled quote is the quote, an unclosed one is an error; ANY backslash inside one is refused, `P-LEX`,
because the server decodes escape sequences such as `\x73` there and the policy does not guess); `$tag$...$tag$` is a heredoc string when the tag is empty or ASCII word
characters and the closing `$tag$` occurs later anywhere, otherwise `$` joins a bare word (bare-word characters are `[A-Za-z0-9_$]`, so `user_id$b$ 'c' $b$`
is a word, a string and then a heredoc opener, for the policy as for the server); whitespace is ` \t\n\f\v`; every other non-ASCII character outside a
literal or comment is refused (the server also skips Unicode whitespace and starts a string at U+2018 and an identifier at U+201C: the policy does not
mirror that, it refuses). Every identifier check (function allowlist, `app` / `system` / `app_meta` names, engines, types, index types, view source and
target) reads a name through one function, so the double-quoted spelling is covered everywhere.

Rules the policy names in its refusals (each has a selftest case, and a permanent mutation case that edits a temp copy of the policy and must go red):
`P-LEX` (the lexer rules above, plus an unterminated literal or comment), `P-SHORT`, `P-ALTER-EMPTY` (no action, or an empty one from a doubled or
trailing comma), `P-CLUSTER` (`ON CLUSTER` anywhere: this unit is one node, see "No Keeper"; `Replicated*` engines are already off the engine
allowlist), `P-COLUMN-CLAUSE` (no column `TTL`, `EPHEMERAL`, `PRIMARY KEY`, `SETTINGS`; one type allowlist for `CREATE TABLE` columns and
`ALTER ADD COLUMN`, so `DOUBLE`/`REAL` cannot smuggle a float money column), `P-COLUMN-TAIL` (after the type only `DEFAULT|MATERIALIZED|ALIAS expr`,
`COMMENT 'x'`, `CODEC(...)` and, in an ALTER, `AFTER col` / `FIRST`, each once, anything else refused), `P-EXPR` (a column or index expression holds
literals, identifiers, operator words, `( ) , + - * / % = < > ! |` and allowlisted function calls only: no `IN`, no subquery word, no dot, so no table
reference), `P-ACTION-TAIL` and `P-INDEX-TAIL` (`COMMENT COLUMN`, `MATERIALIZE INDEX|PROJECTION`, `ADD PROJECTION` and `ADD INDEX` have an exact shape
and nothing may follow it), `P-TRAILING` (no per-query `SETTINGS`, `FORMAT`, `INTO OUTFILE` in an ALTER; a table `COMMENT` is one string), `P-MV-BODY`
and `P-MV-COMMA-JOIN` (a view body has no `SETTINGS`, `FORMAT`, `INTO`, set operation, CTE, and no comma join, whose second table nobody checks),
`P-QUALIFIED` (a dot is allowed in exactly three places: the object name, a view's `TO` target and a `FROM`/`JOIN` source, and each must be exactly
`app.<name>`, the module's one application database, `APP_DB` in the policy, which `migrate.sh` also sets as the migrator's session database `-d app` and the check
compares; every other qualified name, tuple access and cross-database reference is refused; an UNQUALIFIED table name is refused in all three positions too, so the
verdict never depends on the client's session database), `P-INTERNAL` (an exception inside the classifier is a refusal, never a pass), and the existing closed-world refusals (head must be CREATE TABLE /
CREATE MATERIALIZED VIEW / ALTER TABLE on `app.x`; every ALTER action is classified, each comma-separated one separately; engines, `SETTINGS`,
`PARTITION BY`, `ORDER BY`, `TTL` are parsed, not matched; function calls are an allowlist). What denylists remain, and why: the statement-keyword list (`DROP`, `GRANT`, `SYSTEM`, ...) and the `app_meta` / `system` / `DEFINER` / `SECURITY` name check stay as
defence in depth with named messages, never as the control: the head allowlist and the `APP_DB` positions decide, and a backslash-spelled name cannot reach either
list. There is no suppression syntax and no environment switch
that turns a rule off; `MIGRATE_POLICY_MODE=receipt` only makes the runner stricter. Exit status: 0 clean, 1 findings, 2 the policy could not judge
(unreadable or undecodable file, a file with no statement, no migration, a `.sql` that is a directory); the runner and the check read the files through
the same function (`verdict`), and the runner, `dc()` and the live script all stop on any nonzero status.

What this policy does NOT catch: it is a text classifier, not the server's parser. The lexer rules above were read in the pinned tag's source, not
observed on a running server (none was started). The skipped Unicode whitespace set (`skipWhitespacesUTF8`) was not read: the policy refuses non-ASCII
outside literals instead. Expressions are checked for forbidden calls, subqueries and table references, not for cost (a `DEFAULT` that is slow to
evaluate, a skip index over a huge expression). A column `DEFAULT`/`MATERIALIZED` is metadata until a merge or `MATERIALIZE COLUMN`. A
`CREATE TABLE IF NOT EXISTS` on a name that already exists with another shape is a no-op on the server and not detected. The names `events` /
`events_hourly` are the only ones with a declared `ORDER BY` prefix. A forged receipt (see below) is a plain hash. The policy cannot see what is
already on the server: a table created outside migrations.

The pinned ClickHouse image has no python3 and the job needs `clickhouse-client`, which no python image carries; a second pinned job image would
carry its own digest, lock and attack surface for this one step, so the job takes a RECEIPT instead: `dc()` (lib.sh) classifies on the host and
passes `MIGRATE_POLICY_RECEIPT`, a sha256 over `name NUL length NUL content NUL` of the classifier and every migration, which the runner recomputes.
What a matching receipt PROVES: the files the runner sees are byte for byte (names and boundaries included) the files the host classified. What it
does NOT prove: that anyone classified them. It is a plain hash, so anyone who can set the job's environment can compute a receipt for a set the
classifier refuses. The remaining barrier is the grants of `r_migrator`: CREATE TABLE, CREATE VIEW (needed: the allowlist permits exactly one
materialized view per target), ALTER ADD COLUMN/INDEX/PROJECTION, MATERIALIZE INDEX/PROJECTION, COMMENT COLUMN, and SELECT/INSERT on `app.*` (a view reads
its source and writes its target). Nothing a refused statement needs beyond those is granted. A host or image with python3 needs no receipt.
