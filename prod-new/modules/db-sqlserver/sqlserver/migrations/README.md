Forward-only, numbered `NNNN_snake_case.sql`, contiguous from 0001. One transaction per file (the runner opens it; a file never contains BEGIN/COMMIT).
The first statement of every file is `SET XACT_ABORT ON;`. `GO` separates batches (CREATE VIEW must be alone in its batch). The ledger is
`migrations.ledger`; an applied file is never edited (its checksum is compared). No DROP, TRUNCATE, DELETE, UPDATE, EXEC, GRANT or USE here:
destructive changes are an operator's reviewed job outside the runner. Every table: schema `app`, a named PRIMARY KEY with CLUSTERED or NONCLUSTERED stated.
After adding a file: `python3 -I bootstrap/migration_policy.py --receipt migrations` prints the receipt the runner needs.
Exit status of that command: 0 clean (receipt printed), 1 findings, 2 the policy could not judge (no migration in the directory, a file that is not UTF-8 or cannot be read, an internal error: `P-SELF` / `P-INTERNAL`). Every caller stops on any nonzero status; the check imports the same `classify_dir`.
