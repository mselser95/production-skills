# db-oracle: Oracle Database Free

One Oracle Database Free node (a container database with the pluggable database `FREEPDB1`), the vendor's image pinned by digest, hardened accounts, a migration
runner built for DDL that cannot be rolled back, Data Pump backup with a proven restore, the vendor's Prometheus exporter, alert rules with firing and quiet
tests, a runbook, and a static check with a mutation-tested selftest. Everything below marked *observed* was printed by the pinned server in
`scripts/oracle-live.sh` (opt-in, never in CI); nothing is written that the server did not show.

```
bash bootstrap/dc.sh up -d --wait oracle        # secrets first: secrets/README.md. Cold start: see Resources
bash bootstrap/dc.sh exec oracle bash /bootstrap/init.sh   # accounts, hardening, ledger (as SYS, inside the server)
bash bootstrap/dc.sh run --rm migrate                      # the migrations, in the client container (another OS user, network only)
bash bootstrap/dc.sh --obs up -d exporter       # after bootstrap/exporter-config.sh secrets/exporter_config.yaml
```

## Make targets (`oracle/Makefile`)

| Target | What it runs | Where |
|---|---|---|
| `make check-fast` | `scripts/oracle-check.sh`: the static check, no docker, no network, seconds | every CI run of a generated repo (the unit's CI leg) |
| `make verify` | `check-fast`, then `rules-test` (promtool from the pinned Prometheus image checks and fire/quiet-tests the alert rules), then `scripts/tests/oracle-selftest.sh` (the mutation selftest, count equals its hook) | CI |
| `ORACLE_LIVE=1 make test` | `scripts/oracle-live.sh`, the live lane: pulls Oracle Database Free (several GB) under the Oracle Free Use Terms and Conditions (Licence below) and runs for 15 to 30 minutes | **opt-in, never in CI, never a prerequisite of `check-fast` or `verify`** (the check enforces that) |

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
* **What the module check REFUSES by name** (`FORBIDDEN-FEATURE`; the migration runner refuses the same list through the same file, `bootstrap/oracle_sql.py`, which tokenises the SQL first so
  a name inside a string literal is not code and a `--` inside a literal hides nothing): the features **not in Free**: `DGMGRL`, `DATA GUARD`, `STANDBY DATABASE`, `LOG_ARCHIVE_DEST`, `ACTIVE_DATA_GUARD`, `CLUSTER_DATABASE`, `SRVCTL`, `RAC ONE NODE`, `APPLICATION CONTINUITY`, `DBMS_WORKLOAD_CAPTURE`, `DBMS_WORKLOAD_REPLAY`, `DBMS_SQLPA`, `DBMS_RESOURCE_MANAGER`, `DBMS_FLASHBACK.TRANSACTION_BACKOUT`, `FLASHBACK_TRANSACTION_QUERY`, `MOVE DATAFILE`, `POINT IN TIME`, `RECOVER TABLE`, `HEAT_MAP`, `DBMS_ILM`, `ILM POLICY`, `ZONEMAP`, `DBMS_AUTO_INDEX`, `AUTOMATIC INDEXING`, `DBMS_SQLQ`, `OPTIMIZER_REAL_TIME_STATISTICS`, `DBMS_GOLDENGATE`, `ENABLE_GOLDENGATE_REPLICATION`, `COMPRESS FOR QUERY`, `COMPRESS FOR ARCHIVE`, `PARALLEL(`, `PARALLEL_DEGREE`, `ENABLE PARALLEL`, `PARALLEL DML`, `PARALLEL QUERY`, `DBMS_PARALLEL_EXECUTE`, `CONNECTION MANAGER`, `DBMS_LIFECYCLE_MANAGEMENT`. These are errors with **no escape**. The **packs and options that Free includes but
  that cost extra on Standard/Enterprise Edition** (so code that uses them breaks the licence the day it moves): `DBMS_WORKLOAD_REPOSITORY`, `DBA_HIST_`, `V$ACTIVE_SESSION_HISTORY`, `GV$ACTIVE_SESSION_HISTORY`, `DBMS_SQLTUNE`, `DBMS_ADDM`, `DBMS_ADVISOR`, `DBMS_AUTO_SQLTUNE`, `DBMS_SQLDIAG`, `V$SQL_MONITOR`, `DBMS_SQL_MONITOR`, `PARTITION BY`, `SUBPARTITION`, `INMEMORY`, `ENCRYPT`, `ENCRYPTION USING`, `ENCRYPTION_PASSWORD`, `ADMINISTER KEY MANAGEMENT`, `ROW STORE COMPRESS ADVANCED`, `COMPRESS FOR OLTP`, `DBMS_MACADM`, `DBMS_LBAC`, `DBMS_REDACT`. These are refused too, with one escape, **per name and only for this set**: a
  line that carries `free-only: <reason>` is accepted by the check for the names on that line, because on Free the licence allows them (the runner has no escape at all). The module itself
  uses none of them: its first-look queries read `V$` and `DBA_` views only, never AWR, ASH, ADDM or the SQL Tuning Advisor. (`DBMS_STATS`, `EXPLAIN PLAN`, `DBMS_XPLAN` are plain database features, not packs.)
* **Corrections after a review of the list, each re-checked against the licensing manual (https://docs.oracle.com/en/database/oracle/oracle-database/26/dblic/Licensing-Information.html, read 2026-12-08; summarised, not quoted):**
  Virtual Private Database and Fine-grained Auditing (`DBMS_RLS`, `DBMS_FGA`) are in Table 1-11 with no option required, so they are no longer refused; SQL Tuning Sets (`DBMS_SQLSET`) are in Table 1-7 and
  need no Tuning Pack for the listed subprograms, so they are no longer refused (the Tuning Advisor part of `DBMS_SQLTUNE` still is); Flashback Query is not an option anywhere in the tables read (only
  Flashback Transaction and Flashback Transaction Query are listed as EE-and-above, Table 1-5; they stay refused); tablespace groups appear in none of the tables I read, so they are treated as core and no longer refused
  (not found is not the same as confirmed: say so if you rely on it); native network encryption and TLS are no longer part of Advanced Security (Special License Rights text, Table 1-15 context), so this module's
  `sqlnet.ora` is fine; `DBMS_CRYPTO` is not named in what I read and the pattern that hit it (`ENCRYPT`) now ignores a dotted name such as `DBMS_CRYPTO.ENCRYPT`, while a bare `ENCRYPT` column clause,
  `ENCRYPTION USING`, `ENCRYPTION_PASSWORD` (Data Pump file encryption: Advanced Security, Table 1-15) and `ADMINISTER KEY MANAGEMENT` (TDE) stay refused. The Diagnostics/Tuning Pack names stay refused; that
  `V$SQL_MONITOR` needs the Tuning Pack was not re-read in the part of the manual I could fetch.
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
| Native network encryption REQUIRED (AES256 + SHA256 checksum) | `conf/sqlnet.ora`, written into the container by `init.sh` (a bind mount over the image's own file makes the image skip its prebuilt database and run `dbca`, which fails: *observed*, so the file is copied instead; run `init.sh` again after a container is recreated). `init.sh` fails unless a fresh session shows the AES256 adapter in `V$SESSION_CONNECT_INFO`. **What is proven where:** the SERVER refuses any session that does not negotiate AES256 + SHA256 (every client, including SQL*Plus); the migration EXECUTOR additionally REQUIRES both on its own side (`oracle.net.encryption_client`, `encryption_types_client`, `crypto_checksum_client`, `crypto_checksum_types_client`, names read from the shipped `ojdbc11.jar`), because the thin driver otherwise accepts whatever the server settles on. Live: the executor's own session shows the AES256 and SHA256 service lines in `V$SESSION_CONNECT_INFO` (read as SYS while a migration waits for a table lock); against a server switched to `REJECTED` the executor fails to connect (`ORA-12660`, exit 3, nothing ran) while a copy without the four properties connects in clear text. This is **not TLS**: no certificate, no server identity; the exporter's own connection is not asserted separately |
| Unified auditing policies `APP_LOGON_FAILED` and `APP_ACCOUNT_DDL` | unified auditing is on in the image (`V$OPTION`), a core feature with no option licence. Failed logons feed an alert |
| Migration runner: one idempotent statement per file, ledger `started`/`applied`, row-lock for the run, `repair` | Oracle DDL commits implicitly: there is no transaction to wrap a file in. `CREATE ... IF NOT EXISTS` and `DROP ... IF EXISTS` exist from 23ai, which is what makes a re-run safe. `DBMS_LOCK` would need a grant and an instance-wide name; a row lock needs neither and dies with its session |
| `SYSTEM` and `PDBADMIN` locked; the CDB root's only OPEN password account is `SYS` | the image sets both to the SYS password and they accepted TCP logins from the compose network (*observed*: `logged-in-as-SYSTEM`, `logged-in-as-PDBADMIN` before the fix; `ORA-28000` after, and after a container restart). `acl-check` fails if any other account is OPEN with a password, in the PDB or in the root |
| Migrations run in a separate CLIENT container (`migrate`), as another OS user, over the network only | **This is the boundary** (see Migration boundary below). Before it, a migration ran in the server container as `oracle`, which can `CONNECT / AS SYSDBA`: `HOST touch` ran, `CONNECT / AS SYSDBA` and a `#CONNECT / AS SYSDBA` line in the middle of a statement each created a table owned by SYS in the CDB root (*observed*, in the old SQL*Plus path). In the client container (uid 1000, not in `dba`, no SYS secret, read-only root) the same command fails with `ORA-12547` |
| The monitor reads two narrow views, `APP_OBS.FAILED_LOGONS_5M` and `APP_OBS.ACCOUNT_STATE`, never the trail or the dictionary | `APP_OBS` is a schema nobody can log into (`NO AUTHENTICATION`, locked) that holds exactly two `SELECT`s, both `WITH GRANT OPTION`: without the option a view owner cannot let another user read through it (`ORA-41900`, *observed*), so `acl-check` lists that pair as the one allowed grant option. The views are not `SYS`-owned (the vendor advises against objects in SYS). The monitor gets `ORA-00942` on the base trail |
| Service accounts: `PASSWORD_LIFE_TIME UNLIMITED` (lockout after 5 failures and the verify function stay); alerts `OracleAccountExpiry` and `OracleAccountNotOpen` as a net | with a life time, the pooled sessions of a service survive the expiry and a year after the last bootstrap every NEW connection fails: an outage nothing announces. Rotation is a procedure (below) |
| The exporter recycles its connections (`connMaxLifetime: 1m`) | its pooled sessions SURVIVE `ALTER USER ... ACCOUNT LOCK` (*observed*: 2 INACTIVE sessions, reused by every scrape, `oracledb_up` stayed 1 for 90 s and more). With the lifetime, a locked or expired monitor turns `oracledb_up` to 0 within about a minute (63 s measured; the live lane asserts 150 s) |
| The bootstrap's password file and Data Pump's parameter file live on a tmpfs (`/run/ora`) | a SIGKILLed script cannot leave a password on the container's disk layer; `oracle-live.sh` kills a bootstrap and scans the layer for the module's passwords |
| NOARCHIVELOG | `ENABLE_ARCHIVELOG` is read only when the image creates a database and the prebuilt one ships in ARCHIVELOG (*observed*), so `init.sh` switches it off (about 20 s: mount, alter, open, PDBs reopened and their state saved). Archives went to the container's writable layer with nothing deleting them. Lost: point-in-time recovery and RMAN online backups, which the module never offered. Kept: logical backups, instance recovery. Not kept: an alert on the recovery area (there is none) |
| Backup: Data Pump only, `PARALLEL=1`, no compression option | parallel Data Pump is not in Free. RMAN and Flashback Database are in Free and were **not** run (README, Not proven) |
| Exporter: the vendor's `oracle-db-appdev-monitoring` 2.5.3 (`container-registry.oracle.com/database/observability-exporter`, UPL; its source repository's LICENSE.txt is MIT), digest `sha256:3cfbbffd38744d563889442610da76936cfc7b203e2cca79c8272d9d377669ce` | the vendor's own, anonymous pull; the community `oracledb_exporter` is the project it was forked from. Own `metrics.toml` instead of the default file (which reads `gv$` views the least-privilege monitor does not hold) |
| No published port, `cap_drop: ALL`, `no-new-privileges`, `cpus: 2`, `mem_limit: 4g`, `pids_limit: 2048`; the root filesystem stays writable | the database writes under `/opt/oracle` (the image has no read-only mode); the first start also extracts a prebuilt database |
| `NLS_LENGTH_SEMANTICS` stays BYTE, tables say `VARCHAR2(n CHAR)`; money is `NUMBER(12,2)`; times `TIMESTAMP WITH TIME ZONE`; `DATE` refused unless annotated | changing the default is instance-wide and surprises every other schema |

## Resources

Measured on an arm64 Mac (Docker Desktop VM, 16 CPUs shared with other jobs), the pinned digest, limits `--cpus 2 --memory 4g --pids-limit 2048`, `cap_drop: ALL`:

| What | Measured |
|---|---|
| Image on disk | 5.91 GB (arm64; the registry guide asks for 13 GB free for the full image plus a database) |
| Time to healthy, cold volume | 21 s to 199 s on quiet runs (64, 68, 177, 53, 43, 142), 326 and 453 s under load; **5 min 30 s once while the host load average was 160** (the first start extracts a prebuilt database: the log line is "Expanding prebuilt database files"). Size `start_period` and the wait timeout for the slow case |
| Memory right after healthy | 2.2 GiB of the 4 GiB limit (SGA 1.5 GiB + PGA target 0.5 GiB, the Free edition's own caps); 4 GiB was enough, 6 GiB was not needed |
| CPU | 2 threads (`cpu_count` 2); a cold start is CPU-bound for the first minute |
| Processes in the container | about 100 right after start, 330 after the live run's concurrent clients (limit 2048) |
| Data | `app_data` starts at 64 MB, autoextends to 4 GB; the whole tablespace set is under 1 GB after the live run |

## Accounts that can log in

Listed live by `oracle-live.sh` (`FACT OPEN password accounts ...`). Password accounts that are OPEN: in the **CDB root** only `SYS` (needed: the bootstrap and the image's own healthcheck use OS
authentication, and Data Pump's restore does too; a TCP login as SYS stays possible with its password, which is why it is the one account to protect in the secret manager). In **FREEPDB1**: `SYS` and
the five module accounts (`APP_MIGRATOR` owner, `APP_LEDGER` ledger runner, `APP_RW`, `APP_RO`, `ORA_MONITOR`). Locked by the bootstrap: `SYSTEM` (root, every container) and `PDBADMIN`. Every other
OPEN account is schema-only (`NO AUTHENTICATION`, nobody can log in as it, the count is printed). `acl-check` fails on any other OPEN password account, in the PDB and in the root.

## Safe defaults

* Character set `AL32UTF8` (national `AL16UTF16`), *observed*. Database and session time zone `+00:00`; `SYSTIMESTAMP` is `TIMESTAMP WITH TIME ZONE`, `SYSDATE` is the server's wall clock.
* `processes` 200, `sessions` 322 (= 1.5 x processes + 22), `open_cursors` 300, `undo_retention` 900 s, `compatible` 23.6.0, `max_string_size` STANDARD: `conf/settings.table` is read back from the running server.
* **Pool sizing rule:** `pool_max x application instances <= sessions - 25` (the exporter keeps 2, the module's accounts a few); `CLIENT.md`.
* **Network:** native encryption + checksumming required (above). **TLS (`TCPS`) was not configured or run**; the image ships `configTcps.sh`, which this module does not use. Say "encrypted, server not authenticated", not "TLS".
* **Auditing:** unified, two policies (above). `audit_trail` is `NONE` (traditional auditing off).
* **Passwords:** files under `secrets/` (0700 directory), never argv, never environment (compose has no `ORACLE_PWD`; the image reads `/run/secrets/oracle_pwd`). The exporter's config file holds the monitor password and is a compose secret, mode 0444 inside the 0700 directory.
* Recycle bin: on. A `DROP TABLE` without `PURGE` keeps the table as `BIN$...` and its space counts against the quota; it is **not** a rollback of a migration.

## Backup and restore

`bootstrap/backup.sh export` writes `app_<UTC>.dmp` for the application schema into the module's directory object `APP_DUMP_DIR` (`/backup`, a size-capped tmpfs: copy dumps off the container), as
the **owner** (a schema owner may export its own schema; no `DATAPUMP_EXP_FULL_DATABASE`). It runs with `FLASHBACK_SCN=<current SCN>` (`DBMS_FLASHBACK.GET_SYSTEM_CHANGE_NUMBER`: PUBLIC does not hold it on this image, so the owner gets exactly
one `EXECUTE` grant on that package; no `FLASHBACK ANY TABLE`, no export role) so the dump is one point in time; the undo must still cover the export (`undo_retention` 900 s). **`FLASHBACK_TIME=SYSTIMESTAMP` was tried first and is wrong for a restore proof:**
the time-to-SCN mapping is about 3 s coarse, so rows committed in the last seconds were missing (the drill restored `orders` with 0 rows and failed, *observed*). Without either, a dump taken under writes holds each table at its own moment (see
the live numbers in Differences). `backup.sh restore FILE` imports a dump into a **new scratch schema** `DRILL_<8 hex>` (profile `APP_DRILL_PROFILE`, `REMAP_SCHEMA`) as SYS **by OS authentication inside the
container** (`userid="/ as sysdba"` with `ORACLE_PDB_SID`): no password is used for the restore. `backup.sh drill` runs the module's own `export`, restores it into a scratch schema, compares counts and
an `ORA_HASH` row checksum with the live tables, drops the scratch schema, and prints `drill: PASS ...` only when every table has rows and before equals after.
The only `DROP USER` in the module's scripts is `drop_scratch`, which refuses unless the name matches `^DRILL_[0-9A-F]{8}$` **and** the account has `APP_DRILL_PROFILE`: it cannot drop `APP_MIGRATOR`, a PDB or anyone else's schema.

* **RPO** = the time since the last `export` you copied off the container (the module schedules nothing; there is no archived redo, so no point-in-time recovery).
* **RTO** = the measured drill at this size: 39 s on a quiet host (167 to 205 s on earlier, loaded runs), one export of a few rows plus restore plus compare for export + restore + compare of a few rows on the pinned image; it grows with the data and is **not a promise at scale** (Free caps user data at 12 GB, so
  the order of magnitude is minutes, not hours, but it was not measured at 12 GB).
* RMAN backup and Flashback Database are in Free and would add physical and point-in-time recovery (RMAN needs ARCHIVELOG); **neither was run**.

## Migration boundary

**In one sentence: a migration is executed by a JDBC driver that has no client commands, in a client container that is another OS user with no SYS secret, as an account whose privileges bound what any statement can do; the reader decides what may be sent, and a mis-split can only become a server syntax error.** Layers:

| Layer | What it does | Strength |
|---|---|---|
| The migrator account's privileges (`CREATE SESSION/TABLE/SEQUENCE/VIEW`, quota, `EXECUTE` on `DBMS_FLASHBACK`, read/write on the dump directory) | bound what a statement can do over the network: no synonym into another schema, no `dba_users`, no ledger (another account's), no account or grant DDL | **boundary** |
| The `migrate` client container: OS user 1000 (not `oracle`, not in `dba`), no SYS secret, no data volume, no `/backup`, read-only root, no capabilities, network only | there is no OS authentication to use: `CONNECT / AS SYSDBA` fails (`ORA-12547`); a TCP login as SYS needs a password the container does not have | **boundary** (proved live, with the server container as the red control: there the same line becomes SYS) |
| `bootstrap/Exec.java`, run by the image's own JDK (`java Exec.java`, `ojdbc11.jar` from `ORACLE_HOME`) | **no interpreter between the file and the server.** The statements the reader produced arrive as `COUNT n` plus one base64 line each (content cannot be confused with framing; a short, long or malformed input executes nothing), and each goes to the server in one `Statement.execute` with escape processing off: no `executeBatch`, no substitution, no client commands, no prefix character, no terminator, no blank-line rule, no input-line limit. The password is read from the secret file inside Java (not argv, not the environment) | **boundary** (what removes the client class) |
| `oracle_sql.py`, the ONE parser of a migration file (runner and check share it) | tokenises literals, quoted identifiers, comments and hints, splits at code `;`, requires exactly one statement, allowlists the first word (`CREATE ALTER DROP INSERT UPDATE DELETE MERGE COMMENT TRUNCATE RENAME`), refuses account / grant / audit / container statements, the packages revoked from PUBLIC, the options outside Free and a destructive statement without an ack. Its refusals are policy; **its mis-splits are not a risk**: the executor sends text to the server, which answers with a syntax error | policy |
| The reader's LINT (`oracle_sql.py migration FILE`, run by the module check on the module's own files; the runner passes `--no-lint`) | lines SQL*Plus would read as client commands (a first character `# . @ ! $ ~ ? /`), a `;` ending a line inside a comment or literal, a blank line inside the statement. It keeps a migration file safe to paste into SQL*Plus by a human. **Not part of the security argument** | lint |

**What stays on SQL*Plus.** The module's own TRUSTED scripts (`init.sh`, `10-roles.sql`, `20-hardening.sql`, `ledger.sql`, `grants.sql`, the ledger writes of the runner, `backup.sh`, `acl-check`): they ship with the module, are mounted read-only and are not user input. No migration text ever reaches SQL*Plus.

**Executor exit codes** (`Exec.java` header; `migrate.sh` acts on them): `0` every statement ran; `1` a statement failed on the server, or the connection broke while one ran (outcome unknown: the ledger row STAYS `started`, DIRTY, for an operator); `2` refused input (arguments, framing, count, base64, empty statement, bad secret file): nothing connected, nothing ran; `3` could not connect or set the session up (closed port, bad login, encryption not agreed): nothing of the migration ran. For `2` and `3` the runner removes that version's `started` row (a false DIRTY otherwise; if the removal fails it says so and the row stays), and the next run applies the file with no `repair`. Any other code (a killed or crashed JVM) is treated like `1`. The code follows the PHASE, not the exception type: anything unexpected while input and configuration are read (an unreadable or missing secret path, a bad service string) is `2`, anything from the first connect attempt until the session is ready is `3`, and only a failure inside the statement loop is `1`. **If the cleanup delete itself cannot connect**, the `started` row stays and the next run demands `repair` for a file that never ran; tell it by the executor's exit code (2 or 3, printed in the runner's log: `did not run (executor exit N...)` or `could not be removed`) against 1. The secret file may end in one newline (`\n` or `\r\n`, like `lib.sh read_secret`); an empty value, a second trailing newline or an interior line break is refused.

**Encryption of the runner's other sessions.** The ledger writes and the lock session use the interactive client (`sqlplus`), so their encryption rests on the server's `REQUIRED` setting alone: there is no client-side requirement, unlike the executor's JDBC session.

**Who owns what.** `oracle_sql.py` parses; `Exec.java` executes; `migrate.sh` owns the ledger (`started`, `applied`, DIRTY, `repair`), the row lock, the checksums, the file-name rules and the exit codes (75 for a second migrator).

**Why a source launch.** `java Exec.java` (JEP 330) compiles in memory: nothing is written to the read-only root or the tmpfs, no class file outlives the run and nothing needs a build step; the cost is about a second of start-up per migration, which is nothing next to a DDL.

**What was measured.** Over-long input lines: SQL*Plus ignored a line of 5000 characters (`SP2-0027`), so a file the reader had accepted failed under the old path; through the driver the same file applies. Terminator and blank-line differentials in the old path (`CREATE TABLE ... -- x;` newline `CONNE / AS SYSDBA`: SYS created a table in the CDB root in the server container) are gone because no line is read as anything but SQL. Hostile texts fed straight to the executor, bypassing the reader (`HOST id`, `@/etc/passwd`, `CONNE` newline `AS SYSDBA`, `CONNECT / AS SYSDBA`, `SET SQLPREFIX %`, `#CONNECT`, `.`, `EXEC null`, `select &x from dual`), each came back as a server error (`ORA-00900`, `ORA-00911`, `ORA-00922`, `ORA-01008`) with nothing run; the live lane repeats them.

## Rotating a password

Service accounts do not expire. To rotate: write the new value into `secrets/oracle_<account>_password` (the rules in `secrets/README.md`), `bash bootstrap/dc.sh exec oracle bash /bootstrap/init.sh` (it re-applies every password, unlocks the accounts and re-checks them; reuse limits are off so the same value is accepted too), restart the application and the exporter (regenerate `exporter_config.yaml` with `bootstrap/exporter-config.sh` for the monitor). Pooled sessions keep the old password until recycled; a new connection needs the new one. `OracleAccountNotOpen` fires if an account ends up locked or expired.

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
| `-R 3` makes sqlplus safe for untrusted files | **Refuted, and then removed:** `HOST`, `!`, `@`, `SPOOL`, `EDIT` are refused (`SP2-0738`) but `CONNECT`, `SET`, `EXEC` still run, and every later rule on top (prefix character, 158 abbreviations, terminators, blank lines) left another differential between what the reader checked and what the client did (an over-long line was dropped, `SP2-0027`). Migrations now go through a JDBC driver that has no client commands (Migration boundary above) |
| `--` always starts a comment | Not inside a literal: `SELECT '--' FROM dual; GRANT ...` hid the rest of the line from a line-based stripper. The reader now tokenises literals (`'..'`, `q'[..]'`, `n'..'`), quoted identifiers and comments first |
| Revoking PUBLIC's EXECUTE is free of side effects | The revokes invalidated 432 Oracle-owned objects on the pinned image; most revalidate after `UTL_RECOMP.RECOMP_SERIAL` (serial: parallel recompilation is not in Free). 7 did not, and `dba_dependencies` named why: `CTXSYS.TEXTOPTSTATS` needs `HTTPURITYPE`; `MDSYS.SDO_PC_PKG` and `MDSYS.SEM_RDFCTX_DR` need `HTTPURITYPE`, `UTL_FILE`, `UTL_HTTP`, `UTL_TCP`; `GSMADMIN_INTERNAL.DBMS_GSM_*` need `DBMS_SCHEDULER`, `UTL_TCP`. Those three Oracle schemas now get exactly those `EXECUTE`s directly (they had them through PUBLIC; no module account does, and `acl-check` keeps proving it): the live lane then finds **zero** invalid objects. The alternative, keeping `DBMS_SCHEDULER`, `DBMS_JOB` and `DBMS_ADVISOR` out of the revoke list, would not have fixed `HTTPURITYPE`, `UTL_*`. `20-hardening.sql` fails if the revokes leave more invalid objects than before |
| The bootstrap scripts can run right after the instance opens | For about a minute after EVERY instance open (a fresh start, and the reopen after the NOARCHIVELOG switch) the instance's own MMON slaves (`Purge Expired Plan Baselines`, `Cleanup optimizer workload information`...) and AQ slaves hold library cache pins on SYS packages. The deadlock trace named the cycle: `REVOKE EXECUTE ON sys.DBMS_ADVISOR FROM PUBLIC` (the bootstrap) against M002 running `Purge Expired Plan Baselines`, `library cache lock` <-> `library cache pin` (*observed*, once with a sampler running; `ORA-25712` `could not lock object` was seen once on another fresh start, object not captured). `init.sh` therefore waits until none of those background sessions is in a non-idle wait for 10 s in a row (bounded, 150 s; about 12 s measured). The instance's scheduler jobs run on their own clock, so a bounded retry stays (re-run of an idempotent script, 4 tries, only for `ORA-00060` and `ORA-25712`)
| A killed client stops its statement | **Refuted:** the DDL kept waiting for its lock on the server and completed after the runner was killed (the index existed) |
| The image locks the accounts it does not need | **Refuted:** `SYSTEM` and `PDBADMIN` had the SYS password and accepted TCP logins from the compose network (`logged-in-as-SYSTEM`); locked by `init.sh`, still locked after a container restart |
| `ENABLE_ARCHIVELOG=false` turns archiving off | **Refuted for this image:** the variable is read only when the image creates a database; the prebuilt one stays ARCHIVELOG, archiving to `$ORACLE_HOME/dbs/arch` inside the container's writable layer (no recovery area is configured, so no `ORA-00257`; the container disk fills instead). `init.sh` runs the 20 s mount / `NOARCHIVELOG` / open switch |
| The PDB sees the instance's session count | `v$session` in `FREEPDB1` showed 91, the root 92 (`v$process` 95 vs 96): the PDB-local count undercounts the instance-wide `sessions` limit by the sessions of the other containers. The exporter's PDB-local numbers are therefore a lower bound; the 80 percent threshold leaves the margin |
| `ALTER SYSTEM SWITCH LOGFILE` in the PDB switches the log | It returns without error and does nothing (`V$LOG` sequence stayed 1 after three); in the root it moves it (1 to 4). `V$LOG_HISTORY` shows the instance's switches in both containers |
| An export under writes is consistent | Only with `FLASHBACK_SCN` (not `FLASHBACK_TIME=SYSTIMESTAMP`, which drops the last ~3 s of commits): a writer committing an order and its line together while the old export ran produced a dump whose import failed with `ORA-02298: cannot validate (ORDER_ITEMS_ORDER_FK) - parent keys not found` (the lines were read after the orders); with `FLASHBACK_SCN` the restore succeeded with no orphan line (dump 4137 orders while the live table went on to 5089). `oracle-live.sh` repeats the second half on every run |
| Backups restore a schema in place | `drill`: a dump of a scratch schema, dropped, imported: counts and an `ORA_HASH` row checksum identical (the log line `drill: PASS customers|N|hash ...`) |

## Observability

The exporter scrapes `V$` and `DBA_` views with `ORA_MONITOR` (named grants, no `SELECT_CATALOG_ROLE`). `observability/required-metrics.txt` is the contract;
`oracle-live.sh` fails if a name is absent from a real scrape. Alerts and the behaviour that moves each series (all driven live; see the live output):

| Alert | Series | Behaviour that moves it (driven live) |
|---|---|---|
| `OracleDown` | `oracledb_up` | the monitor account LOCKED, its pooled sessions left alone: `oracledb_up` went 1 to 0 in 63 s (`connMaxLifetime: 1m`); before that setting it stayed 1 indefinitely |
| `OracleExporterAbsent` | `absent(oracledb_up)` | the exporter stopped (rule test; not driven live) |
| `OracleRestarted` | `oracledb_instance_uptime_seconds` | a restart (rule test; the live series is the real uptime) |
| `OracleSessionsHigh` / `OracleProcessesHigh` | `oracledb_resource_current_utilization` / `_limit_value` | 30 idle sessions took sessions from 91 to 121 of 322 (the alert needs 258; the series is proven to move, the 80 percent line is a rule test) |
| `OracleBlockedSessions` | `oracledb_locks_longest_wait_seconds` | one session holding a row lock, a second updating the same row: 16 s |
| `OracleTablespaceHigh` / `OracleTablespaceFull` | `oracledb_tablespace_used_percent` | real series per tablespace; filling a 4 GB tablespace was not attempted (rule tests drive both bands) |
| `OracleFailedLogons` | `oracledb_logons_failed_5m` | 12 wrong passwords: 0 to 12 (unified audit); the profile then locked the account (`ORA-28000`) |
| `OracleLongTransaction` | `oracledb_transactions_oldest_seconds` | the lock-holding session's open transaction: 19 s |
| `OracleUserDataNearFreeCap` | `oracledb_userdata_bytes` | creating a 300000-row table moved it live (the 80 percent line, 10.3 GB, is a rule test; filling 10 GB was not attempted) |
| `OracleTempHigh` | `oracledb_tablespace_used_percent{tablespace="TEMP"}` | the series is real; spilling a sort past the PGA was not driven (rule test); the generic tablespace alerts exclude TEMP so the two never page on one condition |
| `OracleRedoSwitchRateHigh` | `oracledb_redo_switches_1h` | three `ALTER SYSTEM SWITCH LOGFILE` moved it live; the 30 per hour line is a rule test |
| `OracleAccountExpiry` / `OracleAccountNotOpen` | `oracledb_accounts_min_days_to_expiry`, `oracledb_accounts_not_open` | locking `APP_RO`, then expiring it (`password expire`), moved `not_open` to 1 live; re-applying the password cleared it |
| `OracleUndoPressure` | `oracledb_undo_snapshot_too_old_errors`, `_out_of_space_errors` | present and 0; `ORA-01555` was not reproduced |
| `OracleScrapeErrors` | `oracledb_exporter_last_scrape_error` | one grant revoked from `ORA_MONITOR` makes it non-zero; restored, it returns to 0 |

Rule tests (`scripts/module-rules-test.sh`, promtool) hold a firing case and a quiet case (`exp_alerts: []`) per alert. There are no two critical alerts on one condition (the
tablespace pair is exclusive: warning above 85 up to 95, critical above 95). `OracleUndoPressure` is not driven live: reproducing `ORA-01555` needs a tiny undo tablespace; its series is
present and 0 in the scrape and its rule is tested with synthetic input.

## Not proven

From the migration-boundary round: the client container was proved on Docker Desktop (arm64) with `user: 1000:1000`; on a Linux host the same uid needs the image's `ORACLE_HOME` readable by others (it was, here) and the secret files readable by uid 1000 (`0444` in a `0700` directory); a client container on another host, and TLS between it and the server, were not run; the executor was proved on the pinned JDK 11 and `ojdbc11.jar` (an image update that drops either one makes `migrate` fail at once, nothing runs); a driver bug that interpreted text on its own (the escape syntax is switched off) is not ruled out by anything but the version pin.

What the review round added: a restore on a Linux amd64 host (the OS-authenticated `impdp` was run on arm64 only); an export under a writer that overruns `undo_retention`; whether `V$SQL_MONITOR`
needs the Tuning Pack and whether tablespace groups are core (neither was in the part of the manual I could read); whether a *new* PUBLIC grant by an Oracle patch is caught (only the targeted names are).

RAC and Data Guard (not in Free at all), **real TLS** (only native encryption was run), upgrades between image tags (`compatible` rises one way), anything in a licensed pack, RMAN and
Flashback, Transparent Data Encryption, performance at size (Free's 2 CPU / 2 GB / 12 GB make load numbers unrepresentative), the `-lite` image, amd64 hardware (the live run was
arm64; the index digest resolves both, the amd64 image was not started), a second node, restoring a dump taken on another version, the unified-audit queue under load, `ORA-01555`
reproduction, identity columns without `CREATE SEQUENCE` (not tested whether it is needed), the licence text inside the image, and a Linux host with a non-root volume owner.
