# sqlite/ - SQLite database unit

SQLite is public domain (no licence to comply with) and is a library, not a server. This module is deliberately different
from the server-engine modules (`db-postgres`, `db-mongo`):

| Server modules | This module |
|---|---|
| a database container, pinned by digest | none: `python3`'s `sqlite3` module is the engine; nothing to deploy |
| roles for app / readonly / migrator / monitor | none: access control is the file's owner and mode (0600, one user), plus the app's own code paths |
| TLS to the server | none: there is no network hop; a network filesystem is the thing to avoid |
| an exporter process | `observability/collect.py`, run from cron, plus counters the application emits |
| the server owns durability and tuning | **the client owns both**: every connection must apply `pragmas.sql` (`CLIENT.md`) |

What replaces the server's safeguards: `pragmas.sql` (single source of the per-connection settings), `STRICT` tables and
`CHECK`s, a foreign-key index rule, forward-only migrations with a checksum ledger, a query-plan gate that runs hermetically,
an online-backup script with a restore drill, and alert rules over file statistics.

## When SQLite is the right store

- One host, one local disk, the application is the only (or the main) writer.
- Writes come from one connection at a time. Readers do not block the writer and the writer does not block readers in WAL mode,
  but there is still exactly one writer at any instant.
- Write rate: commits are limited by one writer and by the disk's flush latency. As an order of magnitude on a local SSD,
  `synchronous=NORMAL` sustains thousands to tens of thousands of small commits per second; `FULL` is bounded by fsync
  latency. Measure on your disk: `scripts/sqlite-live.sh` prints the rate it saw on the machine it ran on.
- Size: comfortable into the tens of gigabytes on one volume (guidance, not an engine limit); backup, restore-drill and
  `VACUUM INTO` time grow linearly with it, so the size you can restore within your recovery target is your real ceiling.
- Embedded in a single service, an edge agent, a job-state or cache store, a small system of record, a test fixture.

## When it is not

- Several hosts need to write the same database: SQLite has no network protocol; use a server engine.
- The file would live on a **network filesystem** (NFS, SMB, a shared cloud mount): WAL needs shared memory between
  processes of one host and the documentation states it does not work over a network filesystem; locking elsewhere is unreliable.
- **Many writers contending** or long write transactions (a network call inside a write transaction): writers queue behind
  one lock and `busy_timeout` turns the queue into latency, then errors.
- A **container with an ephemeral disk**: the file disappears with the container. Mount a persistent local volume and
  back it up off the host.
- Online schema surgery on a hot, large table, or hundreds of connections from separate processes: pick a server.

## Version

Minimum **3.37.0**: `STRICT` tables (3.37.0) are used by every table here. Recommended **3.51.3 or later** (or the fixed
3.50.7 / 3.44.6 maintenance releases): per the SQLite WAL documentation a rare "WAL-reset" bug affecting WAL databases
with two or more connections writing or checkpointing at the same instant exists in releases from 3.7.0 through 3.51.2.
`scripts/sqlite-live.sh` prints the version the host python links so an old build is visible. `PRAGMA optimize=0x10002`
(CLIENT.md) is documented for 3.46.0 and later; on older builds run plain `PRAGMA optimize` instead.

## Query-plan gate, and what it cannot see

`gates/explain-check.py` plans every query in `queries/` against a database it migrates and fills with 300 synthetic rows per
table (a generator that reads the schema, parents before children, foreign keys pointing at real parents; a table it cannot fill is
named in the output as `NOTE unseeded` and planned EMPTY). A plan on synthetic data can differ from production: value skew,
real row counts and `ANALYZE` statistics change the planner's choice. The gate catches the structural mistake (no usable index, a
scan, a temp sort); it does not prove production latency. Re-check a hot query on a copy of production data
(`EXPLAIN QUERY PLAN` after `ANALYZE`) when its table is large or skewed.

A `SEARCH ... USING AUTOMATIC INDEX` plan row is treated as a scan of that table (SQLite builds a throwaway index on every execution,
which reads the whole table), and `uses:` must be an index the plan really names (`USING [COVERING] INDEX x`), not a word that happens to
appear in it. The check also fails when the gate crashes, is killed or exits 0 without its `explain-check: N queries ok` line.

## Migrations: what is enforced, and by what

`bootstrap/migrate.py` is the one runner; `bootstrap/migrate_policy.py` holds the lexer, the splitter and the engine guard. The module check
(`scripts/sqlite-check.sh`, rule MIGRATION) and the runner call the SAME function, `migrate.validate_bytes`, on the bytes of the file, and the
runner calls it again on the exact bytes it is about to execute (a file changed after the first pass is judged again). Three layers:

1. **Text rules** (refused whichever way the engine would read the text): invalid UTF-8; a byte-order mark (SQLite treats U+FEFF as whitespace,
   a reader does not, so `BOM + PRAGMA` used to walk past a first-word check); NUL and every other control character except TAB, LF, CR before LF
   and form feed; a lone CR (a `--` comment ends only at LF, so a CR-terminated file is one comment and nothing runs, yet the ledger said
   applied); an unterminated `/*` (SQLite runs it to the end of the file) or quote or `[`; a character that is not an SQLite token; a file with
   no statement; a last statement without `;`.
2. **Tokenizer policy** (precise messages; one real lexer, SQLite's lexical rules, used by the runner, the check and explain-check). Statement
   boundaries come from the engine itself (`sqlite3.complete_statement` at every `;` the lexer finds, so a trigger body is one statement) and
   the lexer is cross-checked against it: a piece in which the engine would end a statement earlier than the lexer is refused. Closed world, the
   ALLOWLIST of statement heads: `CREATE [UNIQUE] INDEX|TABLE|VIEW|TRIGGER`, `ALTER TABLE`, `DROP TABLE|INDEX|VIEW|TRIGGER`, `INSERT`, `REPLACE`,
   `UPDATE`, `DELETE` (also behind `WITH`). Everything else is a named refusal: `TXN` (BEGIN, COMMIT, END, ROLLBACK, SAVEPOINT, RELEASE), `PRAGMA`,
   `ATTACH`, `DETACH`, `VACUUM`, a dot command, `TEMP-OBJECT`, `VIRTUAL-TABLE`, `EXPLAIN`, a bare `SELECT`/`VALUES`, `ANALYZE`, `REINDEX`,
   `UNKNOWN-STATEMENT`. Any name `schema_migrations` or `sqlite_*` (bare or quoted) is refused (`LEDGER`), and so are `load_extension`,
   `readfile`, `writefile`, `edit`, `fts3_tokenizer`, `zipfile` anywhere in a statement, trigger and view bodies included (`FUNCTION`).
   One statement may be allowed for `SELECT`, `ANALYZE` or `REINDEX` only, by a comment alone on the line(s) directly before it:
   `-- policy-allow: RULE reason` (a reason is mandatory; one rule, one statement; the runner prints the count of suppressions it applied).
   An unknown rule, a missing reason, a suppression the statement does not need, one after the statement started, or one after the last
   statement is itself a finding.
3. **Engine guard** (the primary control: it sees what the engine will do, so no lexing difference can fool it): an `sqlite3` authorizer is
   installed around every statement of a migration file and allows only CREATE/DROP of TABLE, INDEX, VIEW, TRIGGER, ALTER TABLE, SELECT,
   READ, INSERT, UPDATE, DELETE, and functions on an allowlist (`abs avg ceil changes char coalesce count date datetime floor format glob
   group_concat hex ifnull iif instr json* julianday last_insert_rowid length like lower ltrim max min nullif printf quote random randomblob
   replace round rtrim sign strftime substr sum time total trim typeof unicode unixepoch upper zeroblob` and a few more, see
   `FUNC_ALLOW`). It denies TRANSACTION, SAVEPOINT, PRAGMA (except the `quick_check` an ALTER issues itself), ATTACH, DETACH, ANALYZE and
   REINDEX (unless suppressed; the REINDEX a CREATE INDEX issues itself is fine), every TEMP object, virtual tables, writes to the ledger,
   writes to `sqlite_*` outside CREATE/ALTER/DROP/ANALYZE, and any function not on the list. The refusal names what was denied.

On the runner's connection: `enable_load_extension(False)`, `SQLITE_DBCONFIG_DEFENSIVE` (no `writable_schema`), `SQLITE_LIMIT_ATTACHED` 0
(each only where this python has the API; the CI image's python 3.14 / SQLite 3.46.1 has all three) and `PRAGMA trusted_schema = OFF` whatever
the pragma file says. The pragma file itself is not a script: only `PRAGMA name = value;` lines with an allowed name and value are read.
The database path must be a plain file path: empty, `:memory:`, `file:` URIs (`mode=`, `vfs=`, `cache=` change the engine), a directory, a
FIFO or a path whose directory does not exist are refused (the runner would otherwise open a private temporary database and report success).
The migrations directory holds only `NNNN_name.sql` regular files and `README.md`: a stray (`.SQL`, `.bak`), a directory or symlink named like
a migration, a missing directory or an empty one is refused. Exit codes: 0 applied, 1 a refusal or finding, 2 usage or self-error (bad path,
unreadable file, a missing install file, a crash). Each file is applied inside one `BEGIN IMMEDIATE` with its ledger row and `user_version`
(DDL is transactional): a failing statement, or a SIGKILL half way, leaves neither the earlier statements nor the ledger row.

Resource bounds, per migration file: a wall-clock budget (`--max-seconds`, default 60 s, monotonic clock, a progress handler every 1000 VM
operations); on expiry the statement is interrupted, the whole file rolls back, no ledger row is written, the message starts `BUDGET` and the exit
code is 1 (the migration is the problem, not the environment). A growth allowance (`--max-growth-mb`, default 256 MiB, `PRAGMA max_page_count`
set to pages + allowance while the file runs and restored after; hitting it rolls back with `GROWTH`, exit 1). Engine limits on the runner's
connection, read back by the selftest: string/blob 16 MiB (a 900 MB `randomblob()` is refused, and SQLite's `printf('%.*c', 900000000, 'x')` returns
NULL instead of a string, so it is a NOT NULL violation or a stored NULL, never a disk-filling value), SQL text 4 MiB, compound select 100,
expression depth 200, 100000 VDBE ops, 32 function arguments, LIKE pattern 10000, trigger depth 100, no worker threads, no ATTACH. Waiting for the
write lock is retried for at most 30 s, then a clean refusal (exit 1). A single C call that does not return to the VM (a huge `zeroblob` within the
limit, a big sort) is bounded by the limits, not by the budget; the budget is checked between VM operations.

The limits a migration author will actually meet, with the engine's own messages: a compound SELECT of more than 100 terms (`too many terms in
compound SELECT`); an expression deeper than 200, for instance a chain of 400 `+` (`Expression tree is too large (maximum depth 200)`); a statement
whose compiled program exceeds 100000 operations, for instance an 80,000-item `IN (...)` list (the runner prints `OP-LIMIT ... statement too large:
its compiled program exceeds the operation limit (100000), or the engine ran out of memory`; python raises the same empty `MemoryError` for both and it carries no error code, so the two cannot be told apart; split the statement or load the values from a table); a string or blob over 16 MiB
(`string or blob too big`). No refusal prints an empty reason. The silent one: an oversize FORMATTED value such as `printf('%.*c', 900000000, 'x')`
yields NULL under the length limit, not an error, so in a NULLABLE column it is stored as NULL and the file applies with exit 0 (a STRICT table does
not stop it; only NOT NULL does). Put NOT NULL on every column filled by computed text.

Triggers and views a migration creates run LATER, under the APPLICATION's connection and settings, outside the runner's authorizer, limits and
budget: `CREATE TRIGGER ... BEGIN DELETE FROM items; END;` is accepted (only the static denylist applies to its body). The application should set
`PRAGMA trusted_schema = OFF` on every connection, `enable_load_extension(False)`, and ideally its own authorizer. A top-level
`DELETE FROM items;` is allowed by design (only the row-count guard, which a `-- migrate: may-delete` or a direct `DELETE FROM t` satisfies).

What this does NOT catch: a function that is not on the denylist but is used inside a trigger or view body is not vetted by the allowlist
(the CREATE TRIGGER statement is what the guard sees, the body runs later; the denylist above is the static answer, and
`trusted_schema=OFF` on the application connection is the runtime one); data content (an `UPDATE` that sets every price to 0 is legal SQL; only
row COUNTS are compared); a migration that is correct SQL and wrong; `DROP INDEX`/`DROP VIEW` of something an application needs; a SQLite or python
without those APIs (only the CI image's python 3.14 with SQLite 3.46.1 is proven: where the three hardening calls are missing they are skipped silently and the
guard and the tokenizer remain); a hostile `--pragmas` or `--dir` argument the operator chose (they are checked, not
trusted, but the operator owns the machine); two runners on a filesystem whose locks are not honoured (not tested here: only local files were).

## Layout

`pragmas.sql` (the connection contract, machine-read) - `CLIENT.md` (why each pragma) - `migrations/` + `bootstrap/migrate.py` (+ `migrate_policy.py`) -
`queries/` + `gates/explain-check.py` - `backup/` - `observability/` (collector, required metrics, alerts, runbook).
Make targets: `check-fast` (static + plan gate, seconds), `verify` (adds the mutation selftest and promtool rule tests, docker for
promtool only), `test` (the live stress demo, python3 only).
