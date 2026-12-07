Forward-only, numbered `NNNN_snake_case.sql`, contiguous from 0001. One transaction per file (the runner opens it; a file never contains BEGIN/COMMIT).
The first statement of every file is `SET XACT_ABORT ON;`. `GO` separates batches (CREATE VIEW must be alone in its batch). The ledger is
`migrations.ledger`; an applied file is never edited (its checksum is compared). No DROP, TRUNCATE, DELETE, UPDATE, EXEC, GRANT or USE here:
destructive changes are an operator's reviewed job outside the runner. Every table: schema `app`, a named PRIMARY KEY with CLUSTERED or NONCLUSTERED stated.
After adding a file: `python3 -I bootstrap/migration_policy.py --receipt migrations` prints the receipt the runner needs.
