# sqlserver - single-node SQL Server for development and CI

## Licence and edition: read before you use it

SQL Server is **proprietary** software, not open source. The Developer edition this module runs is free for **development and test only**; it may not
serve production traffic. **Whoever runs the container must read and accept the vendor's licence terms themselves** (`ACCEPT_EULA=Y` is that act; this
repository never sets it for you). Status, in one line: the live lane has never been executed; it is owner-run; hermetic acceptance only.

For production you change three things: buy or choose a licensed edition (set `MSSQL_PID` to it, or use a licensed
managed service), replace the throwaway TLS material and passwords with your own, and put the data on storage you back up and monitor.

- The image runs the **Developer** edition (`MSSQL_PID=Developer`). Developer is free for development and test and is **not licensed for production**.
  This module is a dev/CI topology and says so as a limit: before production, set the edition you have bought (Standard, Enterprise, or a licensed
  cloud service) and review the licence terms with whoever owns them. Nothing here is a production deployment.
- The server starts only when the person running it has accepted Microsoft's licence terms: export `ACCEPT_EULA=Y` yourself.
  `compose.yml` passes the variable through and never sets it; an empty value makes the server refuse to start. Read the terms first.
- Image digest and tag live only in `image.lock`; `scripts/sqlserver-check.sh` fails if `compose.yml` differs. The image is amd64 only
  (on an arm64 host it runs under emulation and is slow; first start takes about a minute).

One SQL Server 2022 instance (Linux container, image pinned by digest in `image.lock`), a database `app`, three roles, a forward-only migration
runner with a ledger, a backup job and health queries. `make check-fast` is the hermetic gate (no Docker); `make test` is the live lane.
The reasons behind every setting are in `PRACTICES.md`.

## What you get

| Piece | Where |
|---|---|
| Server, bootstrap job, backup job (hardened: read-only root, no capabilities, non-root uid 10001, loopback port only) | `compose.yml` |
| TLS 1.2 forced, AEAD ciphers only, agent and telemetry off | `conf/mssql.conf` (read at start, mounted read-only) |
| Administrator `ops_admin` (sysadmin), `sa` **disabled** after the first start | `bootstrap/05-admin.sql`, `10-server.sql` |
| Database `app`: contained, READ_COMMITTED_SNAPSHOT ON, Query Store ON, no auto-shrink/auto-close, fixed-MB file growth | `bootstrap/20-database.sql`, `conf/settings.table` |
| Contained users `app_rw`, `app_ro`, `app_migrator`, `app_backup`; login `monitor` (VIEW SERVER STATE only) | `bootstrap/30-roles.sql` |
| Numbered forward-only migrations, ledger `migrations.ledger` | `migrations/`, `bootstrap/migrate.sh`, `bootstrap/migration_policy.py` |
| Backup job (CHECKSUM, COMPRESSION) | `bootstrap/backup.sh` |
| Health and metrics queries | `observability/health-queries.sql` |

## Run it

```
bash sqlserver/bootstrap/tls-init.sh /path/to/secrets        # throwaway CA, server certificate, random passwords (dev only)
export SQLSERVER_SECRETS_DIR=/path/to/secrets ACCEPT_EULA=Y   # you accept the licence terms
bash sqlserver/bootstrap/dc.sh up -d --wait sqlserver
bash sqlserver/bootstrap/dc.sh run --rm policy                # classify the migrations; writes the verdict only when every file is accepted
bash sqlserver/bootstrap/dc.sh run --rm bootstrap             # admin, sa disabled, database, roles, migrations
bash sqlserver/bootstrap/dc.sh --profile backup run --rm backup
bash sqlserver/bootstrap/dc.sh down -v
```

On a Linux host `chown 10001` the secret files (Docker Desktop maps ownership by itself). Real deployments replace `tls-init.sh` with
certificates from your CA and passwords from your secret store; the file names stay.

## Roles (least privilege)

| Account | Kind | May | May not |
|---|---|---|---|
| `ops_admin` | login, sysadmin | bootstrap and operations | be used by an application |
| `sa` | login | nothing: **disabled** after the first start | log in |
| `app_rw` | contained user, role `r_app_rw` | SELECT/INSERT/UPDATE/DELETE on schema `app` | create or alter objects, read the ledger |
| `app_ro` | contained user, role `r_app_ro` | SELECT on schema `app` | write anything |
| `app_migrator` | contained user, role `r_migrator` | CREATE TABLE/VIEW, ALTER on schema `app`, SELECT+INSERT on the ledger | edit or drop the ledger, GRANT, touch the server |
| `app_backup` | contained user, `db_backupoperator` | BACKUP DATABASE | read tables |
| `monitor` | login | VIEW SERVER STATE | read application data |

No application account is in sysadmin or db_owner; no `CONTROL`, no `ALTER ANY`, no `WITH GRANT OPTION` anywhere (the check enforces the grant set in both
directions). Why contained users and not logins: see `PRACTICES.md`.

## Isolation decision

`READ_COMMITTED_SNAPSHOT ON` and `ALLOW_SNAPSHOT_ISOLATION ON`: readers read the last committed version and never block writers (and vice versa); the
cost is version-store space in tempdb and a little CPU. Query code stays at READ COMMITTED; `NOLOCK` / `READUNCOMMITTED` hints are refused by the check.

## Migrations

`migrations/NNNN_snake.sql`, contiguous, forward-only. Each file runs in ONE transaction opened by the runner, starts with `SET XACT_ABORT ON;`, and its
ledger row is inserted in the same transaction. DDL is transactional on SQL Server, so a half-failed migration leaves nothing behind (the live lane proves it).
Two migrators queue on an exclusive application lock; the second finds the version applied and skips. An applied file that is edited later is refused.
Only an allowlist of statements is accepted (CREATE TABLE app.x with a named PRIMARY KEY stating CLUSTERED or NONCLUSTERED, ALTER TABLE app.x ADD one
item, CREATE INDEX, CREATE VIEW without `*`); there is no destructive mode. Rebuilds and drops are a reviewed operator job outside the runner.

### What enforces the migration policy

- The compose service `policy` (`compose.yml`, a digest-pinned python image, `network_mode: none`, read-only root) runs `bootstrap/migration_policy.py --verdict` over
  the mounted `migrations/`. It deletes any verdict of an earlier run FIRST, classifies, and only when every file is accepted writes the verdict (temp file, then
  rename): its own sha256, then `sha256  name` for each file, hashed from the bytes it classified. On a finding (exit 1) or a self-error (exit 2: empty
  directory, undecodable file, internal error) it writes nothing and the service exits non-zero. It is the ONLY service that mounts the `policy_verdict` volume read-write.
- `bootstrap` depends on `policy` with `service_completed_successfully` and mounts the volume `:ro`. `bootstrap/migrate.sh` (the verdict block, before the first
  `sql.sh app_migrator`) fails closed unless the verdict exists, is non-empty, was written by the very `migration_policy.py` it has mounted, lists EXACTLY the files
  present (a file without an entry, or an entry without a file, is refused) and every file hashes to its entry. It checks every file once before any database session
  and again on the private copy it is about to send, so the bytes verified are the bytes applied. It never reads an environment variable for this
  (`MIGRATE_POLICY_RECEIPT` no longer exists). The ledger checksum for an already applied file is unchanged.
- Run `dc.sh run --rm policy` after any change to `migrations/`. Compose is documented to start and wait for a `depends_on` service on `run`; this module's
  selftest does not prove that, and a policy container that already completed may not be re-run. Neither matters for safety: a stale verdict lists a different file
  set or different hashes and the runner refuses it. The runner's refusal is the guarantee, not the ordering.
- Not caught by the policy: whatever the allowlist grammar permits (it judges statements, not intent or data volume, and a `CREATE INDEX` on a large table still
  locks and costs); anything outside `migrations/*.sql`; and the privileges of the database login the runner uses (`app_migrator`, see Roles) bound what an accepted file can do.
- Not defended against: whoever can edit `compose.yml`, the mounted `bootstrap/` directory (policy, runner, `sql.sh`) or write the `policy_verdict` volume (in practice the
  operator of the Docker host) can bypass or replace the gate; the boundary is the same as for the runner itself. The verdict is a file, not a signature.
- Never run against a server in the hermetic suite: the selftest drives the real `migrate.sh` with a fake client, and the policy service and volume permissions are proven
  only by the licence-gated live lane (`make test`), which has not been run for this change.

## Backup and restore

`bootstrap/backup.sh` writes `BACKUP DATABASE ... WITH CHECKSUM, COMPRESSION` into the data volume. It is a smoke test, not disaster recovery: the file shares the disk
with the data. The live lane restores it under another name with `WITH MOVE`, compares row counts and a checksum, and runs `RESTORE VERIFYONLY`.

## Health and metrics

`observability/health-queries.sql` (run as `monitor`): up, encrypted sessions, memory and file counters, blocking, hours since the last full backup, Query Store flag.
Alert on: no answer; any unencrypted session; page life expectancy collapsing; blocking above 5 s; backup older than 26 h; log growth events.

## Client guidance

Use a current driver and keep verification on: `Encrypt=True;TrustServerCertificate=False;` with the CA in the client's trust store, a connect timeout and a command timeout (required: the server enforces no statement timeout, see Query time limits; also `SET LOCK_TIMEOUT`),
the contained user as user and `Database=app` in the connection string (a contained user must name its database). Retry only idempotent work and only on
transient errors (deadlock victim 1205, timeout); never retry a write you cannot prove did not commit. Do not use `sa`.

## Query time limits

SQL Server (pinned 2022 CU27) has **no server-side per-login statement timeout** for a user's own queries. Query timeout is a client setting (the driver's command timeout);
`remote query timeout` covers linked servers only; `query governor cost limit` refuses by the ESTIMATED cost, not by time, and is not shipped. What the module ships is
Resource Governor (`bootstrap/12-governor.sql`, run as ops_admin in master, idempotent): workload group `g_app` for the contained users `app_rw` and `app_ro`, chosen by a
schema-bound classifier function in master, with `REQUEST_MAX_CPU_TIME_SEC = 30`, `REQUEST_MEMORY_GRANT_TIMEOUT_SEC = 10`, `MAX_DOP = 4`.

| Limit | Value | Enforced by the server? |
|---|---|---|
| `REQUEST_MAX_CPU_TIME_SEC` (CPU seconds per batch, not wall clock) | 30 | Yes, but only with trace flag 2422 (set in `conf/mssql.conf`, `[traceflag] traceflag0`). Docs: "resource governor doesn't abort the request by default"; with the flag it "aborts a request with error 10961" (SQL Server 2016 SP2 / 2017 CU3 and later). Without the flag it only raises the `cpu_threshold_exceeded` event. |
| `REQUEST_MEMORY_GRANT_TIMEOUT_SEC` | 10 | Partly: a query "doesn't always fail" at the timeout; it may take the minimum grant and run slowly. |
| `MAX_DOP` | 4 | Yes (a `MAXDOP` hint above it is not honoured); overrides the server and database-scoped setting. |
| `LOCK_TIMEOUT` (session) | not set | **No: a session default** the client sets (`SET LOCK_TIMEOUT 5000`) and can change. The module ships no logon trigger: a trigger runs at login, cannot set a session option for the session, and a faulty one blocks every login. The service must set it. |
| Command timeout | not set | **Client side only.** The service templates must set a command timeout (see Client guidance), a few seconds above the p99 of the slowest legitimate query. |

Exempt on purpose (they stay in the `default` group, which is unlimited): `app_migrator` (index builds and DDL inside `migrate.sh` legitimately run long), `app_backup` (`BACKUP DATABASE`),
`monitor` (the exporter's DMV queries) and `ops_admin`. The check pins the classifier to exactly `app_rw` and `app_ro` and fails when a new application user is neither classified nor exempt.
A session already open when the classifier changes keeps its old group. A classifier error puts a session into `default`, silently: the live lane proves the grouping.
**Edition:** SQL Server 2022 Standard, Web and Express have no Resource Governor (the 2022 editions table row reads "Resource governor | Yes | No | No | No | No", Enterprise first; Developer carries the Enterprise features). On those editions `12-governor.sql` skips every statement behind an `EngineEdition = 3` guard (one `@rg` variable on each statement; `CREATE FUNCTION` stays inside `EXEC`), `init.sh` still succeeds, and there is NO server-side query limit at all: the client command timeout is the only bound. The `[traceflag] traceflag0 = 2422` line is kept on every edition; that it is inert without Resource Governor was not verified.
The CPU check is not instant: the docs say "The detection interval for CPU time usage is five seconds", so an abort can come several seconds past 30 s of CPU. `MAX_DOP = 4` does not bind in this module (`compose.yml` gives the server 2 CPUs); it is the value for a host with more cores.
Not verified at all (no server was started for this module): that `SUSER_SNAME()` returns the contained user's name inside the classifier; the owner-run live lane tests it.

## Observability (overlay)

`bash bootstrap/dc.sh --obs up -d` adds a pinned SQL exporter and a pinned Prometheus (`compose.observability.yml`, images in `observability/image.lock`) in the
server's network namespace; nothing is published. The exporter logs in as `monitor` (VIEW SERVER STATE only) over verified TLS; its whole configuration, DSN
included, is the secret file `mssql_exporter_config` written by `tls-init.sh`. The metric contract is `observability/required-metrics.txt`, the ten alerts
and their fire/quiet tests are in `observability/alerts/`, and every alert has a heading in `observability/RUNBOOK.md`. `make verify` runs promtool on them.
Status: the alert rules are validated with promtool; the exporter's scrape of a live server is written but not yet validated against a running server.

## Migrations run without client directives

Every client session goes through `bootstrap/sql.sh`, which passes `-x` (no `$(var)` substitution) so a file cannot read the session password back; only the
three bootstrap SQL files, which receive hex-encoded passwords as variables, opt out. The classifier refuses `$(`, `!!` and a line starting with `:` in a
migration, and the runner never prints the server's error text (only the file, the error number and the line).

## Selftest

`SELFTEST_ONLY=<regex>` runs only the selftest cases whose label (`<RULE> <name>` for a mutation) matches; it fails when none does and ends with a `filtered run:` line, never an `N ok` count.
`SELFTEST_COUNT_ONLY=1` prints `would run: N ok` without executing a case; a last case in the suite fails when the hook and the run disagree.

## Credentials in the process environment (kept exemptions, researched 2026-12-11)
Two places still hand a password to a process through its environment, on purpose; nothing else in the unit does (no argv, no compose `environment:`).
- **`sql.sh` -> `SQLCMDPASSWORD`.** The image ships the ODBC `sqlcmd` 18 ([sqlcmd utility](https://learn.microsoft.com/sql/tools/sqlcmd/sqlcmd-utility)). The page names exactly three ways to give it a password: `-P` (argv, and the page itself calls it insecure), the `SQLCMDPASSWORD` variable, and an interactive prompt on the console when `-U` is given with neither. It documents no password-file option and no stdin option; the prompt reads the console, not a pipe, so it cannot feed a non-interactive job. The one other documented route is a `:CONNECT ... -U user -P password` line inside a script file, which would keep the password off argv and out of the environment, but this module was not able to prove it: `:CONNECT` opens a second connection and its TLS and `-b` behaviour against the verified-TLS settings (`-N`, the CA as the only trust root) cannot be checked without the image, and every account, the healthcheck and the migrator go through `sql.sh`. A wrong guess breaks login for the whole unit, so the exemption stays. To try it: a live run must show `:CONNECT` keeps verified TLS (a wrong CA is refused), keeps `-b` exit codes, and that `-x` does not disturb it.
- **`entrypoint.sh` -> `MSSQL_SA_PASSWORD`.** The server's first start reads the sa password from this variable ([environment variables for the Linux container](https://learn.microsoft.com/sql/linux/sql-server-linux-configure-environment-variables)); the documentation pages this research could reach list no `_FILE` or stdin variant, so none is used (an `MSSQL_SA_PASSWORD_FILE` is not a documented setting of the image; do not invent one). The variable is exported only while `master.mdf` does not exist; on every later start it is unset, and sa is disabled by the bootstrap.
The static check keeps both as named exemptions (`sqlserver-check.sh` SECRETS rule); a third place is a FAIL.

## Limits

Single node (no availability group, no failover); Developer edition; dev-only throwaway CA; backups on the data disk; recovery model SIMPLE (use FULL plus log backups for point-in-time
recovery); no TDE (enable with a certificate backed up off the host); the 2022 image ships `sqlcmd`, the 2025 images do not (re-pin with a tools job).
