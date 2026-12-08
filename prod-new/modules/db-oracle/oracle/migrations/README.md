# Migrations

Forward only, `NNNN_snake_case.sql`, contiguous from `0001`. **One statement per file**, idempotent (`CREATE ... IF NOT EXISTS`, `DROP ... IF EXISTS`:
both exist from 23ai). Oracle DDL commits implicitly and cannot be rolled back, so a file is never atomic; one statement per file makes "half done" mean
"not done". The runner (`bootstrap/migrate.sh`) keeps a ledger in a schema nobody can log into and takes a row lock for the whole run.

* A destructive statement (`DROP`, `TRUNCATE`, `PURGE`, `ALTER ... DROP`, `MODIFY`, `RENAME`, `DELETE FROM`) needs a `-- destructive-ack: <reason>` line in the file.
  `MODIFY` is on the list because its direction (growing or shrinking a column) cannot be known by reading the statement.
* No `GRANT`, no account, role, profile, tablespace, audit or container DDL: those belong to `bootstrap/`. The two app roles are granted on every table by
  `bootstrap/grants.sql`, which the runner executes as the owner after the migrations.
* The recycle bin is on: `DROP TABLE` without `PURGE` keeps the table, renamed `BIN$...`, and its space counts against the quota until purged. It is not a
  rollback of a migration (the ledger would still say applied); restore from the dump.
* A run killed mid-statement leaves its row `started`: the next run refuses (`DIRTY`). Inspect the schema, then `bash /bootstrap/migrate.sh repair <version>` and run again.
* Killing the runner does not necessarily stop the statement: the server keeps executing it until it notices the dead connection, so the DDL may still complete after the
  `started` row was left behind (the live script prints whether it did). That is why every file is idempotent: after `repair` the file runs again and is a no-op if it already landed.
