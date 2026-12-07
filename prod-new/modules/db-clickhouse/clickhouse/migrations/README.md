# Migrations

Forward-only `NNNN_snake_case.sql` files, applied in order by `bootstrap/migrate.sh` as `app_migrator`; the ledger
`app_meta.schema_migrations` (version, name, sha256 checksum, state started/applied) is written by a different account
(`app_ledger`) and cannot be touched by migration SQL. No down files: fix forward with a new file.

- **Exactly one statement per file**, starting with `CREATE` or `ALTER`. ClickHouse DDL is **not transactional**: there is no
  `BEGIN` and no rollback. A `CREATE`/`ALTER` is atomic per object, but a change that needs two statements is two files, and a
  failure between them leaves the first applied. The ledger keeps the failed version `started` (dirty) and the runner refuses to
  go on until an operator looks (the message names the command).
- Forbidden in a file (runner and check): `GRANT`, `REVOKE`, `DROP`, `TRUNCATE`, `DETACH`, `ATTACH`, `DELETE`, `SYSTEM`, `USE`,
  `SET`, transaction statements, `CREATE DATABASE`. `app_migrator` also has no `DROP`/`TRUNCATE` privilege: a destructive change is
  an operator action as `ch_admin`, with a row-count check, never a migration.
- A lock for the whole run (`app_meta.migration_lock`, an in-memory table created atomically); a second migrator waits
  `MIGRATE_LOCK_WAIT` seconds (default 60), then exits 75.
- Editing an applied file is refused (checksum). Add a new file.
- Materialized views only see rows inserted AFTER they exist; backfill separately.
