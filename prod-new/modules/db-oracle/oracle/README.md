# db-oracle: Oracle Database Free

One Oracle Database Free node (a container database with the pluggable database `FREEPDB1`), the vendor's image pinned by digest, hardened accounts, a migration
runner built for DDL that cannot be rolled back, Data Pump backup with a proven restore, the vendor's Prometheus exporter, alert rules with firing and quiet
tests, a runbook, and a static check with a mutation-tested selftest. Everything below marked *observed* was printed by the pinned server in
`scripts/oracle-live.sh` (opt-in, never in CI); nothing is written that the server did not show.

```
bash bootstrap/dc.sh up -d --wait oracle        # secrets first: secrets/README.md. Cold start: see Resources
bash bootstrap/dc.sh exec oracle bash /bootstrap/init.sh
bash bootstrap/dc.sh --obs up -d exporter       # after bootstrap/exporter-config.sh secrets/exporter_config.yaml
```

## Licence

**This repository ships NO Oracle software.** It holds scripts and configuration plus a *pinned reference by digest* to the vendor's image, which the user
pulls from the vendor's registry. Nothing of Oracle's is copied here.

* **Terms that apply:** *Oracle Free Use Terms and Conditions* (FUTC), last updated 9 June 2021, https://www.oracle.com/downloads/licenses/oracle-free-license.html
  (read 2026-12-08). The image's registry page says "the container image you have selected and all of the software that it contains is licensed under the
  Oracle Free Use Terms and Conditions which is provided in the container image" (https://container-registry.oracle.com/ords/ocr/ba/database/free, read
  2026-12-08). The Database Licensing Information User Manual (https://docs.oracle.com/en/database/oracle/oracle-database/26/dblic/Licensing-Information.html,
  read 2026-12-08) says Oracle AI Database Free "is released under the Oracle Free Use Terms and Conditions".
* **How the terms were accepted:** nothing was clicked. The registry issues an anonymous pull token and serves the repository without an account, a login or
  a click-through; the registry's own guide says "No Podman registry secret is needed to pull the Free image". Pulling the digest below is the whole act.
  **The owner approved accepting these terms on 2026-12-08 for building this module.** The approval does not extend to any other vendor product.
* **Permitted (FUTC):** internal use of the unmodified programs for developing, testing, prototyping and demonstrating applications **and** running them for the
  team's own internal business operations; copies for backup; redistributing the *unmodified* programs and documentation under the same terms **if you charge
  your end users no additional fee for the programs and include a copy of the licence**.
* **Forbidden or limited:** no reverse engineering; keep Oracle's notices; comply with export law; no warranty ("AS IS"); **no production support** from Oracle
  for Free; the programs may send installation/update telemetry (FUTC, Information Collection). **A team must not bake the image into its own redistributed
  artefact** (a product image, an appliance, a customer-facing bundle) without reading the terms: redistribution is allowed only unmodified, free of charge to the
  end user and with the licence included. Building a derived image or committing a container that holds Oracle's files is a redistribution question, not a
  convenience; this module never does it (the image runs as pulled, configuration is mounted).
* **Limits of the Free edition (licensing manual, read 2026-12-08):** 2 CPU threads, 2 GB RAM for the database, 12 GB of user data per database, up to 16 PDBs
  (fewer in practice). A limit that is exceeded is enforced by the server (a failed allocation or an error), not by an honour system.
* **What the Free edition includes and does not (same manual):** *included* options and packs: Partitioning, Advanced Compression, Advanced Security (TDE),
  Database In-Memory (limits apply), Database Vault, Label Security, Multitenant, OLAP, Spatial and Graph, Machine Learning, Data Masking and Subsetting, **Diagnostics
  Pack and Tuning Pack** (controlled by `control_management_pack_access`, which the image ships as `DIAGNOSTIC+TUNING`). *Not included:* Real Application Clusters and
  RAC One Node, Data Guard in all its forms and Active Data Guard, Application Continuity, Real Application Testing, the Cloud Management and Database Lifecycle
  Management Packs, Database Resource Manager, parallel query/DML and **parallel Data Pump**, RMAN table recovery, tablespace point-in-time recovery, Flashback
  Transaction (and Query), online datafile move, Heat Map and Automatic Data Optimization, Zone Maps, Automatic Indexing, SQL Quarantine, Real-Time Statistics,
  Hybrid Columnar Compression, GoldenGate per-PDB capture, Connection Manager, the Database and Messaging Gateways.
* **What the module check REFUSES by name** (`FORBIDDEN-FEATURE`, in migrations, bootstrap, queries, metrics, runbook, compose and scripts; the runner
  `bootstrap/migrate.sh` refuses the same list at run time): the features **not in Free**: `DGMGRL`, `DATA GUARD`, `STANDBY DATABASE`, `LOG_ARCHIVE_DEST`, `ACTIVE_DATA_GUARD`, `CLUSTER_DATABASE`, `SRVCTL`, `RAC ONE NODE`, `APPLICATION CONTINUITY`, `DBMS_WORKLOAD_CAPTURE`, `DBMS_WORKLOAD_REPLAY`, `DBMS_SQLPA`, `DBMS_RESOURCE_MANAGER`, `DBMS_FLASHBACK.TRANSACTION_BACKOUT`, `FLASHBACK_TRANSACTION_QUERY`, `MOVE DATAFILE`, `POINT IN TIME`, `RECOVER TABLE`, `HEAT_MAP`, `DBMS_ILM`, `ILM POLICY`, `ZONEMAP`, `DBMS_AUTO_INDEX`, `AUTOMATIC INDEXING`, `DBMS_SQLQ`, `OPTIMIZER_REAL_TIME_STATISTICS`, `DBMS_GOLDENGATE`, `ENABLE_GOLDENGATE_REPLICATION`, `COMPRESS FOR QUERY`, `COMPRESS FOR ARCHIVE`, `PARALLEL(`, `PARALLEL_DEGREE`, `ENABLE PARALLEL`, `PARALLEL DML`, `PARALLEL QUERY`, `DBMS_PARALLEL_EXECUTE`, `CONNECTION MANAGER`, `DBMS_LIFECYCLE_MANAGEMENT`. Those are errors without an escape. The **packs and options
  that Free includes but that cost extra on Standard/Enterprise Edition** (so code that uses them breaks the licence the day it moves): `DBMS_WORKLOAD_REPOSITORY`, `DBA_HIST_`, `V$ACTIVE_SESSION_HISTORY`, `GV$ACTIVE_SESSION_HISTORY`, `DBMS_SQLTUNE`, `DBMS_ADDM`, `DBMS_ADVISOR`, `DBMS_AUTO_SQLTUNE`, `DBMS_SQLDIAG`, `DBA_SQLSET`, `DBMS_SQLSET`, `V$SQL_MONITOR`, `DBMS_SQL_MONITOR`, `PARTITION BY`, `SUBPARTITION`, `INMEMORY`, `ENCRYPT`, `TABLESPACE GROUP`, `ROW STORE COMPRESS ADVANCED`, `COMPRESS FOR OLTP`, `DBMS_MACADM`, `DBMS_LBAC`, `DBMS_RLS`, `DBMS_REDACT`, `DBMS_FGA`, `DBMS_DATAPUMP_ENCRYPT`. These are refused
  too, with one escape: a line that carries `free-only: <reason>` is accepted, because on Free the licence allows them. The module itself uses none of them: its
  first-look queries read `V$` and `DBA_` views only, never AWR, ASH, ADDM or the SQL Tuning Advisor. (`DBMS_STATS`, `EXPLAIN PLAN`, `DBMS_XPLAN` are plain
  database features, not packs.)
* **Not read:** the licence text that ships inside the image was not extracted and read; the FUTC page and the manual are the sources above.

## Decisions

| Decision | Why |
|---|---|
| The vendor's image `container-registry.oracle.com/database/free:23.26.4.0@sha256:f5a1791bf5628fd1a97e07584ff5ac5537da5021c23e70f5083f48c8fcd6476e` (full variant) | the vendor's own build, anonymous pull, the terms are written for it; `gvenzl/oracle-free` is a third party's repackaging and is not used. `-lite` has no Data Pump and no RMAN (registry guide) |
| Tag **and** index digest in `image.lock`, compose and this README (the check ties them) | a tag moves; the index digest is multi-arch (amd64 and arm64 both resolve) |
| Accounts: `APP_MIGRATOR` owns the schema; `APP_RW`/`APP_RO` own nothing and get their rights through two roles; `APP_LEDGER` writes the ledger that lives in `APP_META`, a schema nobody can log into; `ORA_MONITOR` reads named views | a migration must not be able to forge its own ledger; no account holds DBA, an `ANY` privilege, `UNLIMITED TABLESPACE`, or `ADMIN`/`GRANT OPTION` (`acl-check` proves it through direct grants, roles and PUBLIC) |
| No separate backup account | a schema owner may export its own schema without `DATAPUMP_EXP_FULL_DATABASE`; restore is an operator action as SYS by OS authentication. A backup user would need that role (a deviation from the module's own "no broad role" rule) for no gain |
| Password profile `APP_PROFILE`: 5 failures lock 15 minutes, `ora12c_strong_verify_function`, 40 sessions per user, idle 60 min; reuse limits UNLIMITED | the image's DEFAULT profile has no verify function (*observed*). Reuse limits would make re-running the bootstrap fail with `ORA-28007` (*observed*), and these are service accounts |
| Secrets: files, read by the scripts, handed to sqlplus on STDIN (`connect user/"pw"@//host/svc` as the first line) | argv shows in `ps`; the easy-connect form `user@host/svc` cannot take a prompted password (`SP2-0306`, *observed*). The reader refuses anything outside `[A-Za-z0-9_#.+-]`, 12-128 characters |
| `REVOKE EXECUTE ... FROM PUBLIC` in the PDB for `UTL_FILE`, `UTL_HTTP`, `UTL_TCP`, `UTL_SMTP`, `UTL_INADDR`, `HTTPURITYPE`, `DBMS_LDAP`, `DBMS_JAVA`, `DBMS_JOB`, `DBMS_ADVISOR`, `DBMS_SCHEDULER` | all were executable by PUBLIC on the pinned image (*observed*). Kept, on purpose: `DBMS_LOB`, `DBMS_SQL`, `DBMS_RANDOM`, `DBMS_STATS`, `DBMS_XPLAN`, `DBMS_METADATA`, `DBMS_XMLGEN` (computation over the caller's own objects, or needed by drivers); the live script shows the refusals that matter |
| Native network encryption REQUIRED (AES256 + SHA256 checksum) | `conf/sqlnet.ora`, written into the container by `init.sh` (a bind mount over the image's own file makes the image skip its prebuilt database and run `dbca`, which fails: *observed*, so the file is copied instead; run `init.sh` again after a container is recreated). `init.sh` fails unless a fresh session shows the AES256 adapter in `V$SESSION_CONNECT_INFO`. This is **not TLS**: no certificate, no server identity |
| Unified auditing policies `APP_LOGON_FAILED` and `APP_ACCOUNT_DDL` | unified auditing is on in the image (`V$OPTION`), a core feature with no option licence. Failed logons feed an alert |
| Migration runner: one idempotent statement per file, ledger `started`/`applied`, row-lock for the run, `repair` | Oracle DDL commits implicitly: there is no transaction to wrap a file in. `CREATE ... IF NOT EXISTS` and `DROP ... IF EXISTS` exist from 23ai, which is what makes a re-run safe. `DBMS_LOCK` would need a grant and an instance-wide name; a row lock needs neither and dies with its session |
| Backup: Data Pump only, `PARALLEL=1`, no compression option | parallel Data Pump is not in Free. RMAN and Flashback Database are in Free and were **not** run (README, Not proven) |
| Exporter: the vendor's `oracle-db-appdev-monitoring` 2.5.3 (`container-registry.oracle.com/database/observability-exporter`, UPL; its source repository's LICENSE.txt is MIT), digest `sha256:3cfbbffd38744d563889442610da76936cfc7b203e2cca79c8272d9d377669ce` | the vendor's own, anonymous pull; the community `oracledb_exporter` is the project it was forked from. Own `metrics.toml` instead of the default file (which reads `gv$` views the least-privilege monitor does not hold) |
| No published port, `cap_drop: ALL`, `no-new-privileges`, `cpus: 2`, `mem_limit: 4g`, `pids_limit: 2048`; the root filesystem stays writable | the database writes under `/opt/oracle` (the image has no read-only mode); the first start also extracts a prebuilt database |
| `NLS_LENGTH_SEMANTICS` stays BYTE, tables say `VARCHAR2(n CHAR)`; money is `NUMBER(12,2)`; times `TIMESTAMP WITH TIME ZONE`; `DATE` refused unless annotated | changing the default is instance-wide and surprises every other schema |

## Resources

Measured on an arm64 Mac (Docker Desktop VM, 16 CPUs shared with other jobs), the pinned digest, limits `--cpus 2 --memory 4g --pids-limit 2048`, `cap_drop: ALL`:

| What | Measured |
|---|---|
| Image on disk | 5.91 GB (arm64; the registry guide asks for 13 GB free for the full image plus a database) |
| Time to healthy, cold volume | 64 s, 68 s and 177 s on three quiet runs; **5 min 30 s once while the host load average was 160** (the first start extracts a prebuilt database: the log line is "Expanding prebuilt database files"). Size `start_period` and the wait timeout for the slow case |
| Memory right after healthy | 2.2 GiB of the 4 GiB limit (SGA 1.5 GiB + PGA target 0.5 GiB, the Free edition's own caps); 4 GiB was enough, 6 GiB was not needed |
| CPU | 2 threads (`cpu_count` 2); a cold start is CPU-bound for the first minute |
| Processes in the container | about 100 right after start, 330 after the live run's concurrent clients (limit 2048) |
| Data | `app_data` starts at 64 MB, autoextends to 4 GB; the whole tablespace set is under 1 GB after the live run |

## Safe defaults

* Character set `AL32UTF8` (national `AL16UTF16`), *observed*. Database and session time zone `+00:00`; `SYSTIMESTAMP` is `TIMESTAMP WITH TIME ZONE`, `SYSDATE` is the server's wall clock.
* `processes` 200, `sessions` 322 (= 1.5 x processes + 22), `open_cursors` 300, `undo_retention` 900 s, `compatible` 23.6.0, `max_string_size` STANDARD: `conf/settings.table` is read back from the running server.
* **Pool sizing rule:** `pool_max x application instances <= sessions - 25` (the exporter keeps 2, the module's accounts a few); `CLIENT.md`.
* **Network:** native encryption + checksumming required (above). **TLS (`TCPS`) was not configured or run**; the image ships `configTcps.sh`, which this module does not use. Say "encrypted, server not authenticated", not "TLS".
* **Auditing:** unified, two policies (above). `audit_trail` is `NONE` (traditional auditing off).
* **Passwords:** files under `secrets/` (0700 directory), never argv, never environment (compose has no `ORACLE_PWD`; the image reads `/run/secrets/oracle_pwd`). The exporter's config file holds the monitor password and is a compose secret, mode 0444 inside the 0700 directory.
* Recycle bin: on. A `DROP TABLE` without `PURGE` keeps the table as `BIN$...` and its space counts against the quota; it is **not** a rollback of a migration.

## Backup and restore

`bootstrap/backup.sh export` writes `app_<UTC>.dmp` for the application schema into the module's directory object `APP_DUMP_DIR` (`/backup`, a size-capped tmpfs: copy dumps off the container).
`bootstrap/backup.sh drill` creates a scratch schema `DRILL_<8 hex>` (profile `APP_DRILL_PROFILE`), copies the three tables, records counts and a row checksum, exports it, **drops the
scratch schema**, imports it, compares, drops it again. It prints `drill: PASS ...` only when every table has rows and before equals after. The only `DROP USER` in the
module's scripts is `drop_scratch`, which refuses unless the name matches `^DRILL_[0-9A-F]{8}$` **and** the account has `APP_DRILL_PROFILE`: the tool cannot drop `APP_MIGRATOR`, a PDB or anyone else's schema.
RMAN backup and Flashback Database are in Free and would add physical and point-in-time recovery; **neither was run**.

## Differences an application developer will meet

Each row was printed by the pinned server in `oracle-live.sh` (a `FACT` or `PASS` line). **Refuted** rows are things this module expected or Postgres/MySQL habits would suggest, and the server said otherwise.

| You may expect | What the server showed (23.26.4, *observed*) |
|---|---|
| One database, one connection string | A container database with the PDB `FREEPDB1`. As SYS in the root a local `CREATE USER` is refused with `ORA-65096`; all work is in the PDB service |
| A schema is a namespace you create | A schema **is** a user. `APP_MIGRATOR` owns the tables; `APP_META` is a user nobody can log into (`NO AUTHENTICATION`) that owns the ledger |
| `''` and NULL differ | `'' = ''` is not true and `LENGTH('')` is NULL: the empty string is NULL; inserting `''` into a NOT NULL column is `ORA-01400` |
| `VARCHAR(4)` is four characters | `VARCHAR2(4 BYTE)` (the default, `NLS_LENGTH_SEMANTICS=BYTE`) refuses three accented letters (6 bytes) with `ORA-12899`; `VARCHAR2(4 CHAR)` stores them (`bytes=6 chars=3`) |
| `DATE` is a calendar date | It carries a time: `DATE '2026-12-08' + 0.5` is `12:00:00` |
| `NUMERIC(5,2)` | `NUMBER(5,2)` refuses 1000 (`ORA-01438`) and rounds 1.005 to 1.01 |
| Identity columns are like `SERIAL` | `GENERATED ALWAYS AS IDENTITY` refuses an explicit id (`ORA-32795`) |
| No boolean in SQL before 23ai | **Refuted for this version:** `BOOLEAN` is a column type (`customers.active`) |
| `SELECT 1` needs `FROM dual` | **Refuted for this version:** `select 1;` works; `FROM dual` still works |
| A failed privilege is `ORA-01031` | **Partly refuted:** a DML on a table the account can see but not write is `ORA-41900: missing INSERT privilege on ...` (a 23ai message); `ORA-01031` remains for system privileges and DDL; `ORA-00942` when the object is invisible |
| DDL rolls back with the transaction | It commits implicitly: an `INSERT`, then `CREATE TABLE`, then `ROLLBACK` leaves the row (`survived=1`). Hence one statement per migration file |
| `REVOKE` / `CREATE PROFILE` are idempotent or accept `IF NOT EXISTS` | **Refuted:** `CREATE PROFILE IF NOT EXISTS` is `ORA-11600`; a second `REVOKE` is `ORA-01927`; re-applying the same password under a reuse limit is `ORA-28007`. `CREATE TABLE/INDEX IF [NOT] EXISTS` do work |
| `ALTER TABLE ... ADD IF NOT EXISTS (col ...)` | **Refuted:** `ORA-02000: missing NULL keyword`; the module's re-runnable examples use `CREATE INDEX IF NOT EXISTS` |
| A table owner cannot grant on its own table to a stranger | **Refuted:** `APP_MIGRATOR` can `GRANT SELECT ON customers TO app_ledger`. `acl-check` catches it ("APP_LEDGER: object privilege SELECT on APP_MIGRATOR.CUSTOMERS ... outside its allowance") |
| A failed `FOR UPDATE WAIT n` is `ORA-30006` | **Refuted here:** the timeout came back as `ORA-00054` ("Failed to acquire a lock"); the runner maps both to exit 75 |
| `V$RESOURCE_LIMIT` is the place to read the sessions limit | **Refuted:** it returns **no rows** (PDB and root). The exporter reads the `sessions` and `processes` parameters and counts `V$SESSION` / `V$PROCESS` |
| Killing the client stops its statement | The statement runs on in the server until the dead connection is noticed; a killed runner leaves `started` and the DDL may still complete. Inspect before `repair` (see the migration section of `migrations/README.md`) |
| `user@host:1521/svc` with a prompted password | **Refuted:** `SP2-0306`; sqlplus reads the first `/` as the password separator. The module sends `connect user/"pw"@//host:1521/svc` on stdin |
| `SELECT ... FOR UPDATE NOWAIT` / `SKIP LOCKED` | `NOWAIT` on a locked row: `ORA-00054`; `SKIP LOCKED` returns the next row |
| Constraints check per statement | A `DEFERRABLE INITIALLY DEFERRED` unique constraint is checked at `COMMIT`: `ORA-02091` (the transaction is rolled back) |
| `MERGE` is an atomic upsert | Two sessions merging the same new key: the second waits for the first's uncommitted row, then fails with `ORA-00001`. Catch it and retry |
| Literals in SQL are harmless | 300 statements with a literal: **415 hard parses** and 300 cursors in the shared pool; the same 300 with a bind: **8 hard parses**, 1 cursor |
| Estimates are right | Two correlated columns (`city`, `zip`): estimate **20** rows, actual **1000**; after `DBMS_STATS.CREATE_EXTENDED_STATS(... '(CITY, ZIP)')` the estimate is **1000** |
| `DISPLAY_CURSOR ... ALLSTATS LAST` just works | It shows `A-Rows` only for a statement run with `/*+ GATHER_PLAN_STATISTICS */` (`statistics_level` is TYPICAL); an app role has no `V$SESSION` and gets "no SELECT privilege". `EXPLAIN PLAN` + `DBMS_XPLAN.DISPLAY` need nothing special. All permitted in Free: none is a licensed pack |
| Roles from `GRANT role` are available in PL/SQL | Roles are disabled inside definer's-rights PL/SQL; `APP_RW`/`APP_RO` get rights through two roles, so a stored procedure in another schema needs direct grants |
| Backups restore a schema in place | `drill`: a dump of a scratch schema, dropped, imported: counts and an `ORA_HASH` row checksum identical (the log line `drill: PASS customers|N|hash ...`) |

## Observability

The exporter scrapes `V$` and `DBA_` views with `ORA_MONITOR` (named grants, no `SELECT_CATALOG_ROLE`). `observability/required-metrics.txt` is the contract;
`oracle-live.sh` fails if a name is absent from a real scrape. Alerts and the behaviour that moves each series (all driven live; see the live output):

| Alert | Series | Behaviour that moves it (driven live) |
|---|---|---|
| `OracleDown` | `oracledb_up` | the monitor account locked and its sessions killed: `oracledb_up` went 1 to 0 |
| `OracleExporterAbsent` | `absent(oracledb_up)` | the exporter stopped (rule test; not driven live) |
| `OracleRestarted` | `oracledb_instance_uptime_seconds` | a restart (rule test; the live series is the real uptime) |
| `OracleSessionsHigh` / `OracleProcessesHigh` | `oracledb_resource_current_utilization` / `_limit_value` | 30 idle sessions took sessions from 91 to 121 of 322 (the alert needs 258; the series is proven to move, the 80 percent line is a rule test) |
| `OracleBlockedSessions` | `oracledb_locks_longest_wait_seconds` | one session holding a row lock, a second updating the same row: 16 s |
| `OracleTablespaceHigh` / `OracleTablespaceFull` | `oracledb_tablespace_used_percent` | real series per tablespace; filling a 4 GB tablespace was not attempted (rule tests drive both bands) |
| `OracleFailedLogons` | `oracledb_logons_failed_5m` | 12 wrong passwords: 0 to 12 (unified audit); the profile then locked the account (`ORA-28000`) |
| `OracleLongTransaction` | `oracledb_transactions_oldest_seconds` | the lock-holding session's open transaction: 19 s |
| `OracleUndoPressure` | `oracledb_undo_snapshot_too_old_errors`, `_out_of_space_errors` | present and 0; `ORA-01555` was not reproduced |
| `OracleScrapeErrors` | `oracledb_exporter_last_scrape_error` | one grant revoked from `ORA_MONITOR` makes it non-zero; restored, it returns to 0 |

Rule tests (`scripts/module-rules-test.sh`, promtool) hold a firing case and a quiet case (`exp_alerts: []`) per alert. There are no two critical alerts on one condition (the
tablespace pair is exclusive: warning above 85 up to 95, critical above 95). `OracleUndoPressure` is not driven live: reproducing `ORA-01555` needs a tiny undo tablespace; its series is
present and 0 in the scrape and its rule is tested with synthetic input.

## Not proven

RAC and Data Guard (not in Free at all), **real TLS** (only native encryption was run), upgrades between image tags (`compatible` rises one way), anything in a licensed pack, RMAN and
Flashback, Transparent Data Encryption, performance at size (Free's 2 CPU / 2 GB / 12 GB make load numbers unrepresentative), the `-lite` image, amd64 hardware (the live run was
arm64; the index digest resolves both, the amd64 image was not started), a second node, restoring a dump taken on another version, the unified-audit queue under load, `ORA-01555`
reproduction, identity columns without `CREATE SEQUENCE` (not tested whether it is needed), the licence text inside the image, and a Linux host with a non-root volume owner.
