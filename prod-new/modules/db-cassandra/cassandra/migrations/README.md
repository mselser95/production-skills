# migrations/

Forward-only `NNNN_name.cql`, versions 0001.. without gaps. Run by `bootstrap/migrate.sh` as `app_migrator`; every file is
classified first by `bootstrap/cqlclass.py` (the same file the hermetic check imports). Allowed: `CREATE TABLE`,
`CREATE INDEX` (plain, no `USING`), `ALTER TABLE ... ADD`, `WITH` options only from the allowlist (clustering order, compaction
class, `default_time_to_live`, `gc_grace_seconds`, comment). Everything else is refused. `DROP`, `TRUNCATE`, `ALTER ... DROP`,
`ALTER ... WITH` go through `migrate.sh --destructive` (see README). DDL is not transactional: a file that fails halfway
leaves its earlier statements and a `started` ledger row, and later runs refuse it until repaired by hand.
