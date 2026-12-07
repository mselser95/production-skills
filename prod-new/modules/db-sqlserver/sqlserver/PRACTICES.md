# Practices behind this module (written from Microsoft's SQL Server on Linux and security documentation, in our own words)

Each section: what we do, why, and where a rule enforces it.

**Image and licence.** The container needs two things from the person who runs it: the licence terms accepted (`ACCEPT_EULA`) and an edition (`MSSQL_PID`). Developer has every
Enterprise feature and no production right. We pin by digest because tags move, and we replace the image entrypoint with a tiny script so the sa password comes from a secret file instead of a compose
variable. (`IMAGE-PIN`, `HARDENING`, `SECRETS`.)

**sa and the administrator.** `sa` is the best-known login name on the platform, so it is the first target of password guessing. The first start needs it (the image sets its password), then the bootstrap creates a named
administrator and runs `ALTER LOGIN sa DISABLE`. Disabling is reversible by a sysadmin, renaming is not what the docs recommend as a control; we disable. Only one call may use `sa`. (`SA-DISABLED`.)

**Contained users, not logins.** A contained database stores its users and their passwords inside itself. The application therefore needs no server login, cannot hop into other databases, and a restore on
another instance brings the users with it. The price: the connection string must name the database, and the instance option "contained database authentication" must be on. Logins remain only for the
operator and for `monitor`, because the server-state views need a server permission. (`ROLE`, `DB-FILES`.)

**Least privilege.** Permissions are granted to database roles on a schema, never to users one by one and never as CONTROL (which equals ownership) or ALTER ANY (which reaches every object of a class). The migrator
may create and alter in schema `app` but can only read and append to the ledger, which lives in another schema nobody else can touch. Membership of the fixed roles db_owner and sysadmin is a privilege escalation path
and is refused outright; `db_backupoperator` is the one fixed role used, for the backup user. (`ROLE`.)

**TLS and encryption.** `forceencryption` makes every connection encrypted whatever the client asks. We allow only TLS 1.2 and two ECDHE AES-GCM ciphers; older protocols and CBC suites are the usual downgrade targets.
Clients verify the certificate chain (`Encrypt=True`, `TrustServerCertificate=False`); our own wrapper trusts only the CA file and never uses the trust-everything switch. Encryption at rest (TDE) is a
production decision that needs a certificate backup plan, so it is stated as a limit rather than switched on in a throwaway container. (`TLS`, `CLIENT`.)

**Isolation.** Under the default READ COMMITTED, readers take shared locks and block behind writers. `READ_COMMITTED_SNAPSHOT` turns the same level into row-versioned reads: no blocking between readers and writers, at the cost of
version-store space in tempdb. `NOLOCK` looks like the same cure but permits dirty reads, skipped rows and rows read twice; it is banned in every SQL file. (`ISOLATION`, `NOLOCK`.)

**Query Store.** It records query text, plans and runtime statistics inside the database, so a regression after a deployment can be compared with the plan before it. It is on in READ_WRITE mode with a size cap and a stale-query threshold,
so it cannot fill the disk. (`DBSETTINGS`.)

**No auto-shrink, no auto-close.** Shrinking a file fragments indexes and the file grows back; auto-close reopens the database on every first connection. Both are off and read back from the live catalog. (`DBSETTINGS`.)

**Explicit file growth.** FILEGROWTH: data and log files are created with a size, a maximum, and a growth step in fixed MB. A percentage growth step makes ever larger pauses; an unset one uses defaults that differ by version. (`DB-FILES`.)

**Keys.** Every table has a named primary key, and the migration states CLUSTERED or NONCLUSTERED. A clustered key should be narrow, unique, static and ever-increasing; a heap (no clustered index) is
a decision, not an accident, so it is refused here. Foreign-key cascades are refused too, because a cascade deletes silently. (`SCHEMA`, `MIGRATION`.)

**Types.** Money is decimal, never float, real or money; times are datetime2 in UTC; text, ntext, image and timestamp are obsolete. (`SCHEMA`.)

**Views.** `SELECT *` in a view freezes the column list at creation time, and the view then lies after a column is added. Views list their columns. (`VIEW-STAR`.)

**Transactions in migrations.** `SET XACT_ABORT ON` makes a run-time error roll the whole transaction back instead of leaving it half open. Since DDL is transactional here, each migration file is all or nothing, so no "dirty" state exists. The
runner owns BEGIN/COMMIT; files never contain them. (`XACT-ABORT`, `RUNNER`.)

**Backups.** `WITH CHECKSUM` verifies pages while writing, `COMPRESSION` is cheap; a backup that was never restored is a hope, so the live lane restores it elsewhere and compares counts and a checksum. (`BACKUP`, `PROBE`.)

**Health.** One query per question in `observability/health-queries.sql`, run by a login that can read server state and nothing else.
