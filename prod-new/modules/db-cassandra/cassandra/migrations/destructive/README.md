# destructive/

Place a reviewed destructive file (`name.cql`, lowercase letters, digits and underscores) here only if you want it in version control. `migrate.sh --destructive` runs a file against ONE table with the operator-supplied row count; nothing here runs by itself, and the normal run never reads this directory.

The check classifies every file here with the runner's destructive allowlist (`bootstrap/cqlclass.py`, lane `destructive`: TRUNCATE, DROP TABLE, ALTER ... DROP, ALTER ... WITH on `app.*`), and `make lint-migrations` lints them in the same lane: DROP/TRUNCATE are allowed here and ONLY here. Every other rule still applies.
