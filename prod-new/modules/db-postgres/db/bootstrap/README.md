# bootstrap — what runs before migrations

The image's init mechanism (`/docker-entrypoint-initdb.d`) runs these files ONCE,
when the data directory is empty, against a temporary server. Everything here is
idempotent, so it can also be re-run by hand against a live database.

| File | What it does |
|---|---|
| `tls-init.sh` | one-shot container: self-signed DEVELOPMENT certificate into the `dbtls` volume; regenerated when absent or expiring within 30 days (never committed; production mounts a real one at the same paths and does not run this) |
| `10-roles.sh` + `roles.sql` | the role split, the `app` schema, grants, default privileges, per-role `search_path` and timeouts, and the passwords. `10-roles.sh` pipes the four passwords (read from `/run/secrets/*`) to psql's stdin and `roles.sql` sets each with `\password`, which sends only the SCRAM-SHA-256 verifier |
| `20-extensions.sql` | `pg_stat_statements` |
| `timescale/30-timescaledb.sql` | `timescaledb`, Timescale variant only |
| `99-final.sql` | last: `pg_stat_statements_reset()` so the statistics start empty |

## Secrets

Six files in `db/secrets/` (git-ignored; `secrets/*.example` are the tracked templates), mounted by Compose
`secrets:` at `/run/secrets/db_{superuser,migrator,app,readonly,monitor,backup}_password`. No password is in the
container environment, so `docker inspect` and `/proc/<pid>/environ` show none (asserted by the test).
`POSTGRES_PASSWORD_FILE` is the image's own file variable. Create them with random values:

```
cd db/secrets
for f in *.example; do head -c 24 /dev/urandom | od -An -tx1 | tr -d ' \n' > "$(basename "$f" .example)"; done
```

Files are read as uid 70 inside the container, so they are mode 0644; keep `db/secrets/` itself `0700` on a
shared host. `DB_SECRETS_DIR` (see `.env.example`) moves the directory. The files stay mounted in the running
container (a process running as uid 70 there can read them): they are out of `docker inspect` and the
environment, not out of reach of code running inside the container. Production should use the platform's
secret store and rotate; this scaffold only keeps them out of the places that leak by default.

### Why `\password`, and what is NOT leaked

A cleartext password written into an `ALTER ROLE` statement is recorded by `pg_stat_statements` (utility
statements are stored un-normalised) and survives into the running server, where every `pg_monitor` member
can read it; it can also reach the log. `\password` computes the verifier client-side (libpq
`PQencryptPasswordConn`) and sends only an `ALTER ROLE` that carries the `SCRAM-SHA-256$...` verifier, so the cleartext never
exists in SQL text. The init session additionally runs with `pg_stat_statements.track = none` and statement
logging off, `99-final.sql` resets the statistics, and `pg_stat_statements.track_utility = off` in the
server config keeps later utility statements out of the statistics. The test proves, as the monitor role and
as the superuser, before and after a stop/start, that no password value is in `pg_stat_statements`,
`pg_stat_activity`, the container log or anywhere in the data directory.

Residual: the verifier is still an offline-guessing target (as is `pg_authid.rolpassword`, which only the
superuser reads: `app_backup` deliberately holds no `pg_read_all_data`, which would read it too). `10-roles.sh` needs a non-tty stdin (compose gives it one; with a tty psql would prompt
there instead).

### Rotating a password safely

Compute the verifier on the client, never type the cleartext into SQL:

```
docker compose exec -T db sh -c 'umask 077; PGPASSFILE="$(mktemp)"; export PGPASSFILE; trap "rm -f $PGPASSFILE" EXIT; { printf "*:*:*:postgres:"; sed "s/[\\\\:]/\\\\&/g" /run/secrets/db_superuser_password; } > "$PGPASSFILE"; pw="$(cat /run/secrets/db_app_password)"; printf "%s\n%s\n" "$pw" "$pw" | psql -X -h /var/run/postgresql -U postgres -d app -c "\\password app_rw"'
```

(or, interactively, `\password app_rw` in `psql`; the role changing its OWN password does the same).
Update the secret file first, then run it. The defaults here are `log_statement = none` and
`track_utility = off`, so even a cleartext `ALTER ROLE` with a password is not logged or recorded, but it is
still visible in `pg_stat_activity` to `pg_monitor` while it runs, and in a slow-statement log line; do not
rely on that. PostgreSQL always lets a role change its own password (`ALTER ROLE` on itself); nothing
revokes that, and it is a residual of this design.

## Timeouts are guard-rails, not a control

`statement_timeout`, `lock_timeout` and `idle_in_transaction_session_timeout` set per role are DEFAULTS.
`statement_timeout` is a `user`-context setting: any role may `SET statement_timeout = 0` in its session and
may persist `ALTER ROLE <itself> SET statement_timeout = 0` (PostgreSQL lets every role change its own
session defaults). `GRANT SET ON PARAMETER` only governs superuser-context settings and nothing prevents
this. The test names the fact (`app-timeout-is-a-default-not-a-control`). They protect against accidents (a
slow query nobody noticed), not against a hostile client. A control would be a pooler or proxy that enforces
the limit outside the database (or a client that cannot run arbitrary SQL).

## Other databases, network and container

- `PUBLIC` loses CONNECT and TEMP on `postgres` and `template1` (the application database already did), so no
  application role can connect there. Database ACLs are NOT copied by `CREATE DATABASE`: a database created
  later starts with `PUBLIC` CONNECT/TEMP again and needs its own revoke; the contents of `template1`'s
  `public` schema are copied.
- `pg_hba.conf` (exact rule table asserted): `reject` for physical replication for everyone and for the
  superuser `postgres` over any TCP address, then scram-sha-256 on the unix socket and `hostssl` only. The
  superuser logs in only through the socket inside the container (`docker exec`).
- The `db` container runs as uid 70 with `cap_drop: ALL` and no `cap_add` (it needs none: the volume is already
  owned by uid 70), `read_only: true` with tmpfs for `/tmp` and `/run/postgresql`. `tls-init` keeps only
  `CHOWN`, read-only root. Both asserted from `docker inspect` and `/proc/1/status`.
- The certificate is a DEVELOPMENT one (self-signed, 365 days, regenerated within 30 days of expiry). A real
  deployment mounts a CA-issued certificate and key at `/tls/server.crt` and `/tls/server.key` (key 0600, owned
  by uid 70), rotates them with the issuer, and does not run `tls-init`.

## Here vs in migrations

Here: what must exist before the first migration runs, and what a migration must
not be able to change: roles and their attributes and passwords, role-level
settings (timeouts, `search_path`), database-level privileges, the application
schema and its owner, default privileges, extensions that need a restart or
superuser to install.

In migrations (`db/migrations`, T24): every table, index, constraint, view,
function and the grants specific to one object. A migration runs as
`app_migrator` and never creates roles or extensions.

## Roles

| Role | Login | Purpose |
|---|---|---|
| `app_owner` | no | owns schema `app` |
| `app_migrator` | yes | DDL in `app`; member of `app_owner` (may `SET ROLE app_owner`) |
| `app_rw` | yes | SELECT/INSERT/UPDATE/DELETE on `app` tables, sequence use; cannot create anything |
| `app_ro` | yes | SELECT on `app` |
| `app_monitor` | yes | member of `pg_monitor`, nothing else; reads statistics |
| `app_backup` | yes | no predefined role; USAGE on `app` and SELECT on its tables and sequences (existing and future), nothing else; `pg_dump` only (see Backup); connection limit 2; no statement, lock or idle-in-transaction limit |

None is superuser, createdb, createrole, replication or bypassrls. Only the
bootstrap superuser (`postgres`) is superuser. The outbox overlay adds one more
(`app_outbox_relay`, `db/outbox/README.md`).

## Migrations

`db/py/migrate.py` applies `NNNN_name.sql` files in order, as `app_migrator`, and records each in
`app_meta.schema_migrations` (stream, version, name, sha256). A migration and its ledger row are one transaction
(DDL is transactional here), so a failed migration leaves nothing and no repair state. The ledger is outside what a
migration can touch: `outbox/bootstrap/15-ledger.sql` (an init file of the overlay `compose.outbox.yml`; a deployment without the overlay runs it once as the superuser) creates it owned by `app_ledger`; the migrator may only SELECT it and call
`app_meta.record_migration()`, which accepts exactly the next version of a stream. A migration may hold only the
statement kinds `db/py/sqlclass.py` allows (no GRANT, DROP, data change, transaction control, CONCURRENTLY, DO);
privileges stay here, in the bootstrap. The runner refuses an applied file that changed, a gap, and a second migrator
at the same time (exit 75 after `--lock-wait`). `--stream` names an independent ledger (a service's own migrations and
the outbox's live side by side). Proven against a real server by the `runner_*` cases of `scripts/db-outbox-live.sh`.

## Backup

Logical, per database: `pg_dump -Fc` as `app_backup` (read-only, no REPLICATION, no write grant), over TLS,
by `bootstrap/backup.sh`, run as the on-demand compose service `backup` (profile `backup`, so `up` never
starts it). RPO is the interval between runs; there is no point-in-time recovery (that would need
`REPLICATION`, a WAL archive and an hba rule this module rejects on purpose: the reversal trigger).

Run it (host directory `DB_BACKUP_DIR`, default `./backups`, must exist and be writable by uid 70):

```
mkdir -p backups && sudo chown 70:70 backups && chmod 0755 backups     # uid 70 writes; the archives inside are 0600
docker compose run --rm backup
```

What one run does, in this order, and stops at the first failure with nothing stamped: `pg_dump` into a
temporary name (`--lock-wait-timeout=60s`, so a table lock held by someone else fails the run after 60 s
instead of waiting forever) · the archive must be non-empty and `pg_restore --list` must read it (an image
without `pg_restore` fails the run, it does not skip the check) · rename to `app-<UTC time>.dump` (mode
0600) · write `postgres_backup_last_success_timestamp_seconds` to `backup_last_success.prom` through a
temporary file in the same directory, `chmod 0644`, rename. The stamp is world-readable on purpose: the
node textfile collector runs as another uid. The directory is 0755 owned by uid 70, so the collector can enter it. The password reaches `pg_dump` through a 0600 `PGPASSFILE` in a private temporary directory (removed on exit; the container gets a `/tmp` tmpfs for it), built from the secret
file, never argv and never the environment.

Overlapping runs are not supported (they share temporary names inside the same second and the stamp
file): schedule them further apart than a dump takes.

Schedule it from the host (cron or a systemd timer, daily is what the alert thresholds assume), shipping
the archive OFF the host (object storage, another machine) is the operator's job and is not done here: an
archive on the database's own disk survives nothing that kills the disk. Pruning old archives is the
operator's job too. Point the node exporter's textfile collector at `DB_BACKUP_DIR`.

What the dump does NOT cover, by design (least privilege: `app_backup` has USAGE on schema `app` and SELECT on
its tables and sequences, granted by `roles.sql` and by default privileges for objects the migrator or owner
create later, and holds no predefined role):
- Objects the SUPERUSER creates in schema `app` (a hand-run script as `postgres`): the default privileges
  above apply only to objects created by `app_migrator` or `app_owner`. The operator must
  `GRANT SELECT ON <table or sequence> TO app_backup` (or run `ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN
  SCHEMA app GRANT SELECT ON TABLES TO app_backup;` and `ALTER DEFAULT PRIVILEGES FOR ROLE postgres IN SCHEMA app
  GRANT SELECT ON SEQUENCES TO app_backup;`) before the next dump, else `pg_dump` fails.
- A schema a migration creates besides `app` is not readable: an operator must `GRANT USAGE ON SCHEMA <s>` and
  `GRANT SELECT ON ALL TABLES IN SCHEMA <s> TO app_backup;`, `GRANT SELECT ON ALL SEQUENCES IN SCHEMA <s> TO app_backup;` and add the matching
  `ALTER DEFAULT PRIVILEGES`. Until then `pg_dump` fails loudly and nothing is stamped.
- Large objects: the module uses none; a dump of them needs ownership or `pg_read_all_data`, not granted.
- Row-level security: the module has no policies; a table with RLS would need `app_backup` to bypass it
  (`BYPASSRLS` is refused here) or `--enable-row-security`, with the incomplete dump that implies.
- Roles and passwords (recreated by `roles.sql`), and the system catalogs.
- Timescale variant: the extension's configuration schemas (`_timescaledb_catalog`, `_timescaledb_config`) get
  read-only grants in `timescale/30-timescaledb.sql`; whether a non-superuser dump needs more is unproven
  until the Timescale leg runs.

A long dump is one long transaction: expect `PostgresLongRunningTransaction` (open for more than five
minutes) to fire while it runs. The exporter series is not per user, so the alert cannot exclude
`app_backup`; schedule the dump outside business hours or accept the page, and do not silence the alert
for the rest of the day.

Restore (the drill, and the real thing): create an empty database, then restore the archive into it.

```
docker compose exec -T db sh -c 'umask 077; PGPASSFILE="$(mktemp)"; export PGPASSFILE; trap "rm -f $PGPASSFILE" EXIT; { printf "*:*:*:postgres:"; sed "s/[\\\\:]/\\\\&/g" /run/secrets/db_superuser_password; } > "$PGPASSFILE"; psql -X -h /var/run/postgresql -U postgres -c "CREATE DATABASE app_restore"'
docker compose exec -T db sh -c 'umask 077; PGPASSFILE="$(mktemp)"; export PGPASSFILE; trap "rm -f $PGPASSFILE" EXIT; { printf "*:*:*:postgres:"; sed "s/[\\\\:]/\\\\&/g" /run/secrets/db_superuser_password; } > "$PGPASSFILE"; pg_restore --no-owner --no-acl --exit-on-error -h /var/run/postgresql -U postgres -d app_restore' < backups/app-<time>.dump
```

(Run the second command with the host's access to the archive: it is 0600 owned by uid 70, so read it as
that user or copy it with its owner.) The Timescale variant needs `SELECT timescaledb_pre_restore();`
before `pg_restore` and `SELECT timescaledb_post_restore();` after it, in the target database. Passwords
and roles are not in the archive: roles come from `roles.sql` on a fresh cluster. CI restores the schemas
`app` and `dbboot_other` into a scratch database and compares row counts; a restore of a production-size
archive, and the textfile collector actually scraping the stamp, are the operator's to prove.
