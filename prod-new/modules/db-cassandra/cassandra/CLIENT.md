# Client contract

- Connect with TLS (`ssl_context` trusting `secrets/cassandra_ca`) to port 9042 as `app_rw` or `app_ro`; certificate names: `cassandra`, `localhost`, `127.0.0.1`.
- Credentials come from files, never environment or argv. The driver's `PlainTextAuthProvider` reads the role name and the password file.
- Use prepared statements; every statement is keyspace-qualified (`app.table`); the application role cannot create tables.
- Consistency LOCAL_QUORUM for reads and writes (QUORUM at most); no `ALLOW FILTERING` (the server refuses it), no unbounded `IN`, always a `LIMIT`.
- Read one partition per query; the hot queries are in `queries/` and are the only shapes the schema is built for. Add a query = add a table in a migration.
- Never delete inside a live partition on a TWCS table; let TTL expire it. Writes carry the table's default TTL.
- Page results (driver fetch size), do not raise `LIMIT` past 1000, keep batches single-partition and below 5 KiB.
