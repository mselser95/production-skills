# migrations/

Forward-only, numbered `NNNN_name.sql` (four digits, contiguous from 0001, lowercase name). Never edit an applied
file: the ledger table `schema_migrations` stores a SHA-256 of each applied file and the runner refuses a changed
one. To fix a mistake, add the next number.

`python3 bootstrap/migrate.py DB` applies pending files in order, each in its own `BEGIN IMMEDIATE` transaction
together with its ledger row and `PRAGMA user_version = N`, then runs `foreign_key_check` and `integrity_check`.
It refuses a gap, an out-of-order file, a changed checksum and a database whose `user_version` disagrees with the
ledger. SQLite DDL is transactional, so a failing file leaves no trace. Statements that cannot run inside a
transaction (changing `journal_mode`, `VACUUM`) do not belong in a migration.

## What a migration file may contain (closed world)

Only these statements: `CREATE [UNIQUE] INDEX`, `CREATE TABLE`, `CREATE VIEW`, `CREATE TRIGGER`, `ALTER TABLE`, `DROP TABLE|INDEX|VIEW|TRIGGER`,
`INSERT`, `REPLACE`, `UPDATE`, `DELETE` (also behind a `WITH`). Every statement ends with `;`. Everything else is refused before anything runs, by name:
`BEGIN`, `COMMIT`, `END`, `ROLLBACK`, `SAVEPOINT`, `RELEASE` (a `BEGIN ... END` inside `CREATE TRIGGER` is fine), every `PRAGMA` (the runner owns
`foreign_keys` and `user_version`), `ATTACH`, `DETACH`, `VACUUM`, dot commands (`.read`), `CREATE TEMP ...`, `CREATE VIRTUAL TABLE`, `EXPLAIN`, a bare
`SELECT`, `ANALYZE`, `REINDEX`, `load_extension` and the other file-reaching functions, and any mention of `schema_migrations` or a `sqlite_*` name:
the runner owns the transaction, the ledger and the one database, and a stray `COMMIT` would persist half a file while the ledger stays behind.
The same words in comments and string literals are not a problem. The file must be UTF-8 without a byte-order mark, without control characters
(TAB, LF, CR before LF and form feed are fine), without a lone CR and without an unterminated `/*` or quote. A bad file is refused before anything is applied.

A bare `SELECT`, an `ANALYZE` or a `REINDEX` is allowed one statement at a time by a comment alone on the line before it, with a reason:

    -- policy-allow: REINDEX the collation of sku changed in this file
    REINDEX items_sku_uq;

The runner prints how many such suppressions a file used. A suppression naming an unknown rule, with no reason, that the next statement does not
need, placed after the statement began or after the last statement is a finding. The migrations directory holds only `NNNN_name.sql` files and this
`README.md`; a stray, a `.SQL`, a directory or a symlink named like a migration, or an empty directory is refused.

## Rebuilding a table (the only way to change most column definitions)

SQLite cannot alter every column in place, so the usual procedure is: create the new table, copy the rows, drop the old
table, rename the new one, recreate indexes and triggers. With `foreign_keys=ON` (the connection contract) the DROP deletes
the child rows through `ON DELETE CASCADE`, or fails, and turning the pragma off inside a migration does nothing because
the pragma is ignored inside a transaction. So:

- In normal mode the runner REFUSES a file that drops a table another table references, and tells you about rebuild mode.
- Put `-- migrate: rebuild` as the very first line of the file. The runner then switches `foreign_keys` OFF outside the
  transaction, runs the file in `BEGIN IMMEDIATE`, and before COMMIT requires `PRAGMA foreign_key_check` to return nothing and
  every existing table the file does not mention to have kept its rows. Any failure rolls the whole file back; afterwards
  `foreign_keys` is ON again.
- Recreate every index, trigger and view that referenced the old table in the same file, and copy every column you keep.
- Take a backup (`backup/backup.sh`) before a rebuild of a large table: the copy is a rewrite of the whole table.


## Rows may not vanish by accident

Before COMMIT the runner compares row counts, table by table, with the counts before the file. A table that ends with fewer rows
fails the file (rolled back, with the table, the counts and the directive to add) unless the loss was announced. Two ways:

- a line `-- migrate: may-delete TABLE` in the leading comment block of the file (one per table; allowed in both modes, and the only
  way in rebuild mode, where the rebuilt table is always named and a copy with a `WHERE` would otherwise slip through), or
- in normal mode only: the table is the DIRECT TARGET of a `DELETE FROM t`, a `DROP TABLE [IF EXISTS] t`, a `REPLACE INTO t` or an
  `INSERT OR REPLACE INTO t` (a leading `WITH` clause is skipped). Nothing else exempts a table: not an `UPDATE`, not a name inside a
  subquery, a CTE, a trigger body or a comment.

So `DELETE FROM items WHERE id = 1` fails when items have children that cascade away, and needs `-- migrate: may-delete stock_moves`
on its first lines; `DELETE FROM stock_moves` alone is fine. A `DROP TABLE [IF EXISTS] [schema.]name` of a table another table
references is refused in normal mode however the name is quoted. Directives live in the first lines of the file: `-- migrate: rebuild`
must be line 1; the `may-delete` lines follow it (or start the file in normal mode).

## Directives are validated

Any line that starts `-- migrate:` must be one of exactly two forms, or the file is refused before it runs (the check rule MIGRATION
applies the same test statically): `-- migrate: rebuild` (line 1 only) and `-- migrate: may-delete TABLE` (ONE table per line; a comma
list is an error). They count only in the leading comment block; the same text further down is an error too, so nobody believes it
took effect. A `may-delete` that names a table that does not exist when the file starts (a typo) is refused at that file's turn, with
the database left as the previous files made it.
