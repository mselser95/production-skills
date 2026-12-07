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

## Layout

`pragmas.sql` (the connection contract, machine-read) - `CLIENT.md` (why each pragma) - `migrations/` + `bootstrap/migrate.py` -
`queries/` + `gates/explain-check.py` - `backup/` - `observability/` (collector, required metrics, alerts, runbook).
Make targets: `check-fast` (static + plan gate, seconds), `verify` (adds the mutation selftest and promtool rule tests, docker for
promtool only), `test` (the live stress demo, python3 only).
