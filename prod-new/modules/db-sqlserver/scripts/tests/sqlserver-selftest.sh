#!/usr/bin/env bash
# sqlserver-selftest.sh - hermetic: drives scripts/sqlserver-check.sh over scratch copies of the real module, one or more mutations per rule (including the
# bypasses reviewers found elsewhere: other spellings of a grant, quoted identifiers, a duplicate config key, an ALTER-added column, an unlisted file the tools
# would read, a foreign script in the shared root scripts/ directory). Each mutation is asserted APPLIED (the tree differs afterwards) and must turn its rule RED
# with its message; the unmutated control must be green; ordinary changes (a new table, a new index, a bigger file) must stay GREEN without any repin.
# One python process checks every copy (--batch). bash, python3 and coreutils only; no docker, no network.
# It REFUSES to run on the host (run it in a container: the copies are many small files and the suite is part of the heavy gates); CI=true or
# SQLSERVER_SELFTEST_HOST=1 override. Prints `N ok, M failed`; exit 1 on any failure.
#   SELFTEST_ONLY_RULE=RULE runs only that rule's cases (the neuter script uses it);  SQLSERVER_CHECK=path uses another copy of the check.
#   SELFTEST_ONLY=<regex> runs only the cases whose label ("<RULE> <name>" for a mutation, the name for any other case) matches, and FAILS when it matches none;
#   a filtered run ends with a DISTINCT line (`filtered run: S of N selected, X passed, Y failed`, no `N ok`), so it is never read as the suite's count.
#   SELFTEST_COUNT_ONLY=1 prints `would run: N ok` (N = every case a full run reports, the filters ignored; it may run on the host: it executes no case) and
#   exits 0. Every case is one entry of ONE registry (REG), counted by the hook and iterated by the run; the last case checks the hook against the run.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
CHECK=${SQLSERVER_CHECK:-$MOD/scripts/sqlserver-check.sh}
if [ -z "${SELFTEST_COUNT_ONLY:-}" ] && [ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] && [ ! -f /.dockerenv ] && [ -z "${CI:-}" ] && [ "${SQLSERVER_SELFTEST_HOST:-}" != 1 ]; then
  echo "REFUSED: this selftest does not run on the host; run it in a container (docker run --rm --user 1000:1000 -v <copy>:/w:ro ... bash /w/scripts/tests/sqlserver-selftest.sh)" >&2; exit 2
fi
if [ -f "$MOD/module.json" ]; then MF=1; echo "manifest cases: run"; else MF=0; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ "${SELFTEST_ANNOUNCE_ONLY:-}" = 1 ] && exit 0
T=$(mktemp -d "${TMPDIR:-/tmp}/sqlserver-selftest.XXXXXX"); trap 'rm -rf "$T"' EXIT
python3 -I - "$MOD" "$CHECK" "$T" "$MF" "${SELFTEST_ONLY_RULE:-}" "$HERE/$(basename "${BASH_SOURCE[0]}")" <<'PY'
import hashlib, os, re, shutil, subprocess, sys
MOD, CHECK, T, MF, ONLY = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1", sys.argv[5]
SELF = sys.argv[6]
CNT, SEL = os.environ.get("SELFTEST_COUNT_ONLY"), os.environ.get("SELFTEST_ONLY")
S = "sqlserver/"
def digest(root):
    h = hashlib.sha256()
    for dp, dn, fn in sorted(os.walk(root)):
        dn.sort()
        for f in sorted(fn):
            p = os.path.join(dp, f); st = os.lstat(p)
            h.update(("%s %o %s\n" % (p[len(root):], st.st_mode, os.readlink(p) if os.path.islink(p) else hashlib.sha256(open(p, "rb").read()).hexdigest())).encode())
    return h.hexdigest()
def sub(rel, old, new, all_=False):
    def f(root):
        p = os.path.join(root, rel); s = open(p).read()
        if old not in s: raise SystemExit("mutation anchor not found in %s: %r" % (rel, old))
        open(p, "w").write(s.replace(old, new) if all_ else s.replace(old, new, 1))
    return f
def append(rel, text):
    def f(root): open(os.path.join(root, rel), "a").write(text + "\n")
    return f
def write(rel, text):
    def f(root):
        p = os.path.join(root, rel); os.makedirs(os.path.dirname(p), exist_ok=True); open(p, "w").write(text)
    return f
def delete(rel):
    def f(root): os.unlink(os.path.join(root, rel))
    return f
def rename(a, b):
    def f(root): os.rename(os.path.join(root, a), os.path.join(root, b))
    return f
def symlink(rel, target):
    def f(root): os.symlink(target, os.path.join(root, rel))
    return f
def drop_module_json(root): p = os.path.join(root, "module.json"); os.path.exists(p) and os.unlink(p)   # tolerant: an assembled repository has no module.json
def many(*fs):
    def f(root):
        for g in fs: g(root)
    return f
CO, CF, SH = S + "compose.yml", S + "conf/mssql.conf", S + "bootstrap/"
GATE_LINE = '[ "${ACCEPT_EULA:-}" = Y ] || { echo "FAIL ACCEPT_EULA=Y must be exported by the person who accepts the licence terms"; exit 1; }'
G12 = SH + "12-governor.sql"
def no_user_creation(root):
    d = os.path.join(root, S, "bootstrap")
    for f in sorted(os.listdir(d)):
        if f.endswith(".sql"):
            q = os.path.join(d, f); t = open(q).read()
            open(q, "w").write(t.replace("CREATE USER ", "CREATE USR ").replace("CREATE LOGIN ", "CREATE LGN "))
R30, R10, D20, LED = SH + "30-roles.sql", SH + "10-server.sql", SH + "20-database.sql", SH + "ledger.sql"
M1, M2, M5 = S + "migrations/0001_customers.sql", S + "migrations/0002_orders.sql", S + "migrations/0005_customer_order_totals.sql"
LIVE, MUTS, RM = "scripts/sqlserver-live.sh", "scripts/tests/sqlserver-live-mutants.sh", S + "README.md"
def mig(n, body): return write(S + "migrations/%04d_x_%d.sql" % (n, n), "SET XACT_ABORT ON;\n" + body)
PWV = "ab" + "cd1234" + "efgh"
# (name, rule, mutation, message fragment, manifest-only)
RED = [
 ("manifest names another unit", "MODULE-JSON", sub("module.json", '"unit_kind": "database"', '"unit_kind": "service"'), "module.json must be exactly", True),
 ("a script placed by scripts/** that no rule scans", "MODULE-JSON", write("scripts/extra.sh", "echo hi\n"), "not on MODULE_SCRIPTS", True),
 ("repo.yaml without this unit", "REPO-YAML", many(drop_module_json, write("repo.yaml", 'units:\n  - { id: "x", kind: "database", language: "mysql", path: "x" }\n')), "no unit database/sqlserver", False),
 ("image digest differs from image.lock", "IMAGE-PIN", sub(CO, "sha256:4402d880dd4c", "sha256:aaaaaaaaaaaa", True), "differs from image.lock", False),
 ("image.lock tag latest", "IMAGE-PIN", sub(S + "image.lock", "sqlserver.tag = 2022-CU27-ubuntu-22.04", "sqlserver.tag = latest"), "non-latest tag", False),
 ("image.lock stale", "STALE", sub(S + "image.lock", "verified_utc = 2026-12-07", "verified_utc = 2020-01-01"), "over 365 days", False),
 ("cap_drop emptied", "HARDENING", sub(CO, "cap_drop: [ALL]", "cap_drop: []"), "cap_drop", False),
 ("a capability added back", "HARDENING", sub(CO, "cap_add: [NET_BIND_SERVICE]", "cap_add: [NET_BIND_SERVICE, SYS_ADMIN]"), "cap_add must be exactly", False),
 ("a job gains a capability", "HARDENING", sub(CO, "    pids_limit: 200\n", "    pids_limit: 200\n    cap_add: [NET_RAW]\n"), "cap_add must be exactly", False),
 ("a job loses read_only", "HARDENING", sub(CO, "    read_only: true\n    cap_drop: [ALL]\n    security_opt: [\"no-new-privileges:true\"]\n    cpus: 1\n    mem_limit: 256m", "    read_only: false\n    cap_drop: [ALL]\n    security_opt: [\"no-new-privileges:true\"]\n    cpus: 1\n    mem_limit: 256m"), "read_only must be true", False),
 ("root user", "HARDENING", sub(CO, 'user: "10001:10001"', 'user: "0:0"'), "non-root", False),
 ("privileged key", "HARDENING", sub(CO, "    read_only: true", "    privileged: true\n    read_only: true"), "'privileged'", False),
 ("network_mode host", "HARDENING", sub(CO, 'network_mode: "service:sqlserver"', "network_mode: host"), "network_mode", False),
 ("no pids_limit on a job", "HARDENING", sub(CO, "    pids_limit: 200\n", ""), "pids_limit is required", False),
 ("docker socket mounted", "HARDENING", sub(CO, "      - ./migrations:/migrations:ro\n", "      - ./migrations:/migrations:ro\n      - /var/run/docker.sock:/var/run/docker.sock\n"), "volumes must be exactly", False),
 ('governor: CPU limit lifted to unlimited', 'GOVERNOR', sub(G12, "REQUEST_MAX_CPU_TIME_SEC = 30", "REQUEST_MAX_CPU_TIME_SEC = 0"), 'must be exactly the pinned statement list', False),
 ('governor: memory-grant timeout dropped', 'GOVERNOR', sub(G12, "REQUEST_MEMORY_GRANT_TIMEOUT_SEC = 10, ", ""), 'must be exactly the pinned statement list', False),
 ('governor: MAX_DOP widened', 'GOVERNOR', sub(G12, "MAX_DOP = 4", "MAX_DOP = 0"), 'must be exactly the pinned statement list', False),
 ('governor: classifier also limits the migrator', 'GOVERNOR', sub(G12, "N''app_ro''", "N''app_ro'', N''app_migrator''"), 'must map exactly', False),
 ('governor: classifier forgets app_ro', 'GOVERNOR', sub(G12, "IN (N''app_rw'', N''app_ro'')", "IN (N''app_rw'')"), 'must map exactly', False),
 ('governor: classifier not schema-bound', 'GOVERNOR', sub(G12, "WITH SCHEMABINDING ", ""), 'must be exactly the pinned statement list', False),
 ('governor: final RECONFIGURE missing', 'GOVERNOR', sub(G12, "IF @rg = 1 ALTER RESOURCE GOVERNOR RECONFIGURE;\nIF @rg = 0", "IF @rg = 0"), 'must be exactly the pinned statement list', False),
 ('governor: the limits statement only in a comment', 'GOVERNOR', sub(G12, "ALTER WORKLOAD GROUP g_app WITH", "-- ALTER WORKLOAD GROUP g_app WITH"), 'must be exactly the pinned statement list', False),
 ('governor: resource governor disabled', 'GOVERNOR', append(G12, "ALTER RESOURCE GOVERNOR DISABLE;"), 'drop/disable/cpu-cap', False),
 ('governor: init.sh no longer runs it', 'GOVERNOR', sub(SH + "init.sh", "sq ops_admin -d master -i /bootstrap/12-governor.sql", "# sq ops_admin -d master -i /bootstrap/12-governor.sql"), 'init.sh must run 12-governor.sql', False),
 ('governor: trace flag 2422 changed', 'CONF', sub(CF, "traceflag0 = 2422", "traceflag0 = 1204"), 'traceflag.traceflag0 must be 2422', False),
 ('governor: trace flag 2422 only in a comment', 'CONF', sub(CF, "traceflag0 = 2422", "# traceflag0 = 2422"), 'traceflag.traceflag0 must be 2422', False),
 ('governor: trace flag section removed', 'CONF', sub(CF, "[traceflag]\ntraceflag0 = 2422\n", ""), 'traceflag.traceflag0 must be 2422', False),
 ('governor: README claims a timeout only in an HTML comment', 'DOCS', sub(S + "README.md", "no server-side per-login statement timeout", "<!-- no server-side per-login statement timeout -->"), 'must document the query limits', False),
 ('governor: edition guard declaration removed', 'GOVERNOR', sub(G12, "DECLARE @rg int = CASE WHEN CAST(SERVERPROPERTY(N'EngineEdition') AS int) = 3 THEN 1 ELSE 0 END;\n", ""), 'must be exactly the pinned statement list', False),
 ('governor: guard widened to every edition', 'GOVERNOR', sub(G12, "AS int) = 3 THEN", "AS int) >= 1 THEN"), 'must be exactly the pinned statement list', False),
 ('governor: one statement runs unguarded', 'GOVERNOR', sub(G12, "IF @rg = 1 ALTER WORKLOAD GROUP", "ALTER WORKLOAD GROUP"), 'must be exactly the pinned statement list', False),
 ('governor: a user created in another bootstrap file, unclassified', 'GOVERNOR', append(SH + "15-msdb.sql", "CREATE USER app_extra FOR LOGIN monitor;"), "unclassified ['app_extra']", False),
 ('governor: a user created in lower case, unclassified', 'GOVERNOR', append(SH + "15-msdb.sql", "create user app_extra for login monitor;"), "unclassified ['app_extra']", False),
 ('governor: a user created with a bracketed name, unclassified', 'GOVERNOR', append(SH + "15-msdb.sql", "CREATE  USER [app_extra] FOR LOGIN monitor;"), "unclassified ['app_extra']", False),
 ('governor: a user created with a double-quoted name in dynamic SQL, unclassified', 'GOVERNOR', append(SH + "15-msdb.sql", "EXEC(N'CREATE USER \"app_extra\" FOR LOGIN monitor');"), "unclassified ['app_extra']", False),
 ('governor: the user scan matches nothing', 'GOVERNOR', no_user_creation, 'the user scan matched nothing', False),
 ('governor: README forgets the edition limit', 'DOCS', sub(S + "README.md", "Standard, Web and Express have no Resource Governor", "Some editions differ"), 'must document the query limits', False),
 ("conf mounted writable", "HARDENING", sub(CO, "mssql.conf:ro", "mssql.conf"), "volumes must be exactly", False),
 ("licence preset in compose", "HARDENING", sub(CO, "ACCEPT_EULA: ${ACCEPT_EULA:-}", "ACCEPT_EULA: Y"), "accepted by the operator", False),
 ("healthcheck without the wrapper", "HARDENING", sub(CO, '["CMD", "bash", "/bootstrap/healthcheck.sh"]', '["CMD", "true"]'), "healthcheck", False),
 ("restart policy", "HARDENING", sub(CO, '    restart: "no"', "    restart: always"), "restart must be", False),
 ("compose include", "HARDENING", sub(CO, "name: dbsqlserver", "include: [evil.yml]\nname: dbsqlserver"), "top-level key", False),
 ("port published to all interfaces", "PORTS", sub(CO, '"127.0.0.1:${SQLSERVER_PORT:-}:1433"', '"0.0.0.0:${SQLSERVER_PORT:-}:1433"'), "ports must be exactly", False),
 ("flow-style ports", "PORTS", sub(CO, '    ports:\n      - "127.0.0.1:${SQLSERVER_PORT:-}:1433"', '    ports: ["1433:1433"]'), "ports must be exactly", False),
 ("password in environment", "SECRETS", sub(CO, "      MSSQL_PID: Developer\n", "      MSSQL_PID: Developer\n      MSSQL_SA_PASS" + "WORD: " + PWV + "\n"), "not on the allowlist", False),
 ("password assignment in a script", "SECRETS", append(SH + "dc.sh", "DB_PASS" + "WORD=" + PWV), "a password", False),
 ("credentialed URL in the README", "SECRETS", append(RM, "sqlserver://app_rw:" + PWV + "@host:1433/app"), "credentialed URL", False),
 ("example secret holds a real-looking value", "SECRETS", write(S + "secrets/mssql_sa_password.example", "change-me\n" + PWV + "\n"), "placeholder change-me", False),
 ("a real secret file in the unit", "SECRETS", write(S + "secrets/mssql_sa_password", "x\n"), "secret material", False),
 ("duplicate config key", "CONF", sub(CF, "tcpport = 1433", "tcpport = 1433\ntcpport = 1434"), "duplicate key", False),
 ("unknown config key", "CONF", sub(CF, "[memory]", "ipaddress = 0.0.0.0\n\n[memory]"), "not on the allowlist", False),
 ("memory limit above the container", "CONF", sub(CF, "memorylimitmb = 2048", "memorylimitmb = 9999"), "memorylimitmb", False),
 ("agent enabled", "CONF", sub(CF, "enabled = false", "enabled = true"), "sqlagent.enabled", False),
 ("telemetry on", "CONF", sub(CF, "customerfeedback = false", "customerfeedback = true"), "customerfeedback", False),
 ("TLS 1.0 allowed", "TLS", sub(CF, "tlsprotocols = 1.2", "tlsprotocols = 1.0"), "tlsprotocols", False),
 ("encryption not forced", "TLS", sub(CF, "forceencryption = 1", "forceencryption = 0"), "forceencryption", False),
 ("a CBC cipher added", "TLS", sub(CF, "ECDHE-RSA-AES128-GCM-SHA256", "ECDHE-RSA-AES128-GCM-SHA256:AES128-SHA"), "tlsciphers", False),
 ("wrapper trusts the server certificate", "TLS", sub(SH + "sql.sh", "-N -U", "-N -C -U"), "trusting the server certificate", False),
 ("wrapper loses the CA pin", "TLS", sub(SH + "sql.sh", "SSL_CERT_FILE=/run/secrets/mssql_ca", "SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt"), "SSL_CERT_FILE", False),
 ("sqlcmd outside the wrapper", "TLS", append(SH + "backup.sh", "/opt/mssql-tools18/bin/sqlcmd -S localhost -N -Q 'SELECT 1'"), "outside the one verified-TLS wrapper", False),
 ("a second marked negative probe", "TLS", append(LIVE, "x=$(sqlcmd -N -S h) # tls-negative-probe\ny=$(sqlcmd -N -S h) # tls-negative-probe"), "ONE marked", True),
 ("certificates valid for ten years", "TLS", sub(SH + "tls-init.sh", "-days 30 -subj \"/CN=dev-ca\"", "-days 3650 -subj \"/CN=dev-ca\""), "short-lived", False),
 ("GRANT CONTROL", "ROLE", append(R30, "GRANT CONTROL ON SCHEMA::app TO r_app_rw;"), "forbidden privilege word", False),
 ("lowercase grant control", "ROLE", append(R30, "grant control on schema::app to r_app_rw;"), "forbidden privilege word", False),
 ("GRANT ALL", "ROLE", append(R30, "GRANT ALL ON SCHEMA::app TO r_app_ro;"), "forbidden privilege word", False),
 ("GRANT ALTER ANY", "ROLE", append(R30, "GRANT ALTER ANY USER TO r_migrator;"), "forbidden privilege word", False),
 ("WITH GRANT OPTION", "ROLE", sub(R30, "GRANT SELECT ON SCHEMA::app TO r_app_ro;", "GRANT SELECT ON SCHEMA::app TO r_app_ro WITH GRANT OPTION;"), "", False),
 ("bracketed extra grant", "ROLE", append(R30, "GRANT INSERT ON SCHEMA::[app] TO [r_app_ro];"), "grant set differs", False),
 ("multi-line extra grant", "ROLE", append(R30, "GRANT SELECT,\n  UPDATE\n  ON SCHEMA::app\n  TO r_app_ro;"), "grant set differs", False),
 ("a grant removed", "ROLE", sub(R30, "GRANT SELECT, INSERT, UPDATE, DELETE ON SCHEMA::app TO r_app_rw;\n", ""), "grant set differs", False),
 ("app_rw in db_owner", "ROLE", sub(R30, "ALTER ROLE r_app_rw ADD MEMBER app_rw;", "ALTER ROLE db_owner ADD MEMBER app_rw;"), "", False),
 ("an application login", "ROLE", append(R30, "CREATE LOGIN backdoor WITH PASSWORD = 'x';"), "not on the allowlist", False),
 ("monitor made sysadmin", "ROLE", append(R10, "ALTER SERVER ROLE sysadmin ADD MEMBER monitor;"), "sysadmin", False),
 ("sa left enabled (ENABLE)", "SA-DISABLED", sub(R10, "ALTER LOGIN sa DISABLE;", "ALTER LOGIN sa ENABLE;"), "ALTER LOGIN sa DISABLE", False),
 ("a second sa login in init.sh", "SA-DISABLED", sub(SH + "init.sh", "sq --subst ops_admin -i /bootstrap/10-server.sql", "sq sa -i /bootstrap/10-server.sql"), "sa exactly once", False),
 ("sa used in the backup script", "SA-DISABLED", append(SH + "backup.sh", "bash /bootstrap/sql.sh sa -Q x"), "sa principal appears", False),
 ("file growth as a percentage", "DB-FILES", sub(D20, "FILEGROWTH = 64MB)", "FILEGROWTH = 10%)"), "FILEGROWTH in MB", False),
 ("no MAXSIZE", "DB-FILES", sub(D20, "MAXSIZE = 4096MB, ", ""), "FILEGROWTH in MB", False),
 ("not contained", "DB-FILES", sub(D20, "CONTAINMENT = PARTIAL ", ""), "CONTAINMENT = PARTIAL", False),
 ("auto-shrink on", "DBSETTINGS", sub(D20, "SET AUTO_SHRINK OFF", "SET AUTO_SHRINK ON"), "AUTO_SHRINK", False),
 ("auto-close on", "DBSETTINGS", sub(D20, "SET AUTO_CLOSE OFF", "SET AUTO_CLOSE ON"), "AUTO_CLOSE", False),
 ("Query Store off", "DBSETTINGS", sub(D20, "QUERY_STORE = ON", "QUERY_STORE = OFF"), "Query Store", False),
 ("Query Store read-only", "DBSETTINGS", sub(D20, "OPERATION_MODE = READ_WRITE", "OPERATION_MODE = READ_ONLY"), "Query Store", False),
 ("page verify none", "DBSETTINGS", sub(D20, "PAGE_VERIFY CHECKSUM", "PAGE_VERIFY NONE"), "PAGE_VERIFY", False),
 ("trustworthy on", "DBSETTINGS", sub(D20, "TRUSTWORTHY OFF", "TRUSTWORTHY ON"), "TRUSTWORTHY", False),
 ("an extra statement in the database file", "DBSETTINGS", append(D20, "ALTER DATABASE app SET AUTO_CLOSE ON;"), "not on the allowlist", False),
 ("settings table row changed", "DBSETTINGS", sub(S + "conf/settings.table", "db.is_auto_shrink_on = 0", "db.is_auto_shrink_on = 1"), "settings.table", False),
 ("snapshot isolation off", "ISOLATION", sub(D20, "SET READ_COMMITTED_SNAPSHOT ON", "SET READ_COMMITTED_SNAPSHOT OFF"), "READ_COMMITTED_SNAPSHOT", False),
 ("allow snapshot isolation removed", "ISOLATION", sub(D20, "ALTER DATABASE app SET ALLOW_SNAPSHOT_ISOLATION ON;\n", ""), "ALLOW_SNAPSHOT_ISOLATION", False),
 ("a DROP TABLE migration", "MIGRATION", mig(6, "DROP TABLE app.customers;\n"), "DROP is not allowed", False),
 ("a GRANT in a migration", "MIGRATION", mig(6, "GRANT SELECT ON SCHEMA::app TO app_ro;\n"), "GRANT is not allowed", False),
 ("USE in a migration", "MIGRATION", mig(6, "USE master;\n"), "USE is not allowed", False),
 ("EXEC in a migration", "MIGRATION", mig(6, "EXEC sp_executesql N'DROP TABLE app.orders';\n"), "EXEC is not allowed", False),
 ("transaction control in a migration", "MIGRATION", mig(6, "BEGIN TRANSACTION;\n"), "BEGIN is not allowed", False),
 ("ALTER TABLE DROP COLUMN", "MIGRATION", mig(6, "ALTER TABLE app.orders DROP COLUMN status;\n"), "DROP is not allowed", False),
 ("ALTER TABLE ALTER COLUMN", "MIGRATION", mig(6, "ALTER TABLE app.orders ALTER COLUMN status varchar(4);\n"), "ALTER TABLE app.<t> ADD", False),
 ("TRUNCATE in a migration", "MIGRATION", mig(6, "TRUNCATE TABLE app.orders;\n"), "TRUNCATE is not allowed", False),
 ("cascade delete in a foreign key", "MIGRATION", sub(M2, "REFERENCES app.customers (customer_id),", "REFERENCES app.customers (customer_id) ON DELETE CASCADE,"), "DELETE is not allowed", False),
 ("UPDATE data in a migration", "MIGRATION", mig(6, "UPDATE app.orders SET status = 'x';\n"), "UPDATE is not allowed", False),
 ("a migration file with a bad name", "MIGRATION", write(S + "migrations/0006-Bad.sql", "SET XACT_ABORT ON;\n"), "not NNNN_snake_case.sql", False),
 ("a gap in the versions", "MIGRATION", mig(7, "CREATE TABLE app.t7 (id int NOT NULL, CONSTRAINT pk_t7 PRIMARY KEY CLUSTERED (id));\n"), "contiguous", False),
 ("a heap table", "SCHEMA", mig(6, "CREATE TABLE app.heap (id int NOT NULL, v int NULL);\n"), "0 primary key constraints", False),
 ("a primary key without CLUSTERED/NONCLUSTERED", "SCHEMA", sub(M1, "PRIMARY KEY CLUSTERED (customer_id)", "PRIMARY KEY (customer_id)"), "must say CLUSTERED or NONCLUSTERED", False),
 ("an unnamed inline primary key", "SCHEMA", mig(6, "CREATE TABLE app.inl (id int NOT NULL PRIMARY KEY CLUSTERED);\n"), "inline key", False),
 ("a float money column", "SCHEMA", sub(M2, "total_amount decimal(18,2)", "total_amount float"), "imprecise type", False),
 ("a money type", "SCHEMA", sub(M2, "total_amount decimal(18,2)", "total_amount money"), "imprecise type", False),
 ("datetime instead of datetime2", "SCHEMA", sub(M1, "created_at datetime2(3)", "created_at datetime"), "not on the allowlist", False),
 ("a float column added by ALTER", "SCHEMA", mig(6, "ALTER TABLE app.orders ADD ratio float NULL;\n"), "imprecise type", False),
 ("a table in schema dbo", "SCHEMA", mig(6, "CREATE TABLE dbo.t (id int NOT NULL, CONSTRAINT pk_t PRIMARY KEY CLUSTERED (id));\n"), "schema app", False),
 ("a quoted schema-qualified heap", "SCHEMA", mig(6, 'CREATE TABLE [app].[Heap2] ("id" int NOT NULL);\n'), "0 primary key constraints", False),
 ("the ledger loses its primary key", "SCHEMA", sub(LED, "CONSTRAINT pk_ledger PRIMARY KEY CLUSTERED (version)", "CONSTRAINT pk_ledger UNIQUE (version)"), "0 primary key", False),
 ("migration without SET XACT_ABORT ON", "XACT-ABORT", sub(M1, "SET XACT_ABORT ON;\n", ""), "must be SET XACT_ABORT ON", False),
 ("XACT_ABORT OFF", "XACT-ABORT", sub(M1, "SET XACT_ABORT ON;", "SET XACT_ABORT OFF;"), "must be SET XACT_ABORT ON", False),
 ("SELECT * in a view", "VIEW-STAR", sub(M5, "SELECT o.customer_id AS customer_id, COUNT(*) AS order_count, SUM(o.total_amount) AS total_amount", "SELECT *"), "SELECT *", False),
 ("alias.* in a view", "VIEW-STAR", sub(M5, "SELECT o.customer_id AS customer_id, COUNT(*) AS order_count, SUM(o.total_amount) AS total_amount", "SELECT o.*"), "SELECT *", False),
 ("SELECT * in a query file", "VIEW-STAR", write(S + "queries/star.sql", "SELECT * FROM app.orders;\n"), "query file", False),
 ("WITH (NOLOCK) in a view", "NOLOCK", sub(M5, "FROM app.orders AS o", "FROM app.orders AS o WITH (NOLOCK)"), "NOLOCK", False),
 ("lowercase nolock in a query", "NOLOCK", write(S + "queries/dirty.sql", "SELECT o.order_id FROM app.orders AS o with (nolock);\n"), "NOLOCK", False),
 ("READ UNCOMMITTED in a query", "NOLOCK", write(S + "queries/dirty2.sql", "SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;\nSELECT o.order_id FROM app.orders AS o;\n"), "UNCOMMITTED", False),
 ("a compose override file", "TREE", write(S + "compose.override.yml", "services: {}\n"), "not on the unit's file allowlist", False),
 ("a hostile .env", "TREE", write(S + ".env", "COMPOSE_FILE=/evil.yml\n"), "not on the unit's file allowlist", False),
 ("an extra config file", "TREE", write(S + "conf/extra.conf", "[network]\n"), "not on the unit's file allowlist", False),
 ("a symlink in the unit", "TREE", symlink(S + "queries/link.sql", "/etc/passwd"), "not a regular file", False),
 ("dc() loses --env-file /dev/null", "COMPOSE", sub(SH + "lib.sh", " --env-file /dev/null", ""), "hostile env", False),
 ("dc() keeps COMPOSE_FILE", "COMPOSE", sub(SH + "lib.sh", "env -u COMPOSE_FILE ", "env "), "hostile env", False),
 ("a direct docker compose call", "COMPOSE", append(SH + "dc.sh", "docker compose up"), "calls docker compose directly", False),
 ("runner loses the applock", "RUNNER", sub(SH + "migrate.sh", "sp_getapplock", "sp_noop"), "sp_getapplock", False),
 ("runner loses the verdict path", "RUNNER", sub(SH + "migrate.sh", "verdict=/verdict/verdict", "verdict=/nowhere/verdict"), "must keep verdict=/verdict/verdict", False),
 ("runner drops its verdict refusal text", "RUNNER", sub(SH + "migrate.sh", "does not list exactly the migration files", "does not match", True), "does not list exactly the migration files", False),
 ("the runner's directive list drops a word", "RUNNER", sub(SH + "migrate.sh", "cw='reset|ed|quit|exit'", "cw='reset|ed|quit'"), "must equal migration_policy.CLIENT_WORDS", False),
 ("the policy's directive list drops a word", "RUNNER", sub(SH + "migration_policy.py", 'CLIENT_WORDS = ("reset", "ed", "quit", "exit")', 'CLIENT_WORDS = ("reset", "ed", "quit")'), "must equal migration_policy.CLIENT_WORDS", False),
 ("the receipt variable returns in the runner", "RUNNER", append(SH + "migrate.sh", ': "${MIGRATE_POLICY_RECEIPT:-}"'), "MIGRATE_POLICY_RECEIPT is gone", False),
 ("the receipt variable returns in compose", "RUNNER", sub(CO, "      MIGRATIONS_DIR: /migrations\n", "      MIGRATIONS_DIR: /migrations\n      MIGRATE_POLICY_RECEIPT: ${MIGRATE_POLICY_RECEIPT:-}\n"), "MIGRATE_POLICY_RECEIPT is gone", False),
 ("a database session opens before the verdict is read", "RUNNER", sub(SH + "migrate.sh", 'i=0\nfor f in ${files[@]+"${files[@]}"}; do\n  i=$((i+1))', 'bash "$boot/sql.sh" app_migrator -Q x\ni=0\nfor f in ${files[@]+"${files[@]}"}; do\n  i=$((i+1))'), "before the first database session", False),
 ("the runner checks the files against the verdict only once", "RUNNER", sub(SH + "migrate.sh", '  [ "$C" = "${vsums[$k]}" ] ||', '  [ -n "$C" ] ||'), "twice", False),
 ("the policy service gets a network", "HARDENING", sub(CO, 'network_mode: "none"', 'network_mode: "service:sqlserver"'), "network_mode none", False),
 ("the policy service image digest drifts", "IMAGE-PIN", sub(CO, "python:3.12-slim-bookworm@sha256:44cf", "python:3.12-slim-bookworm@sha256:aaaa"), "differs from image.lock", False),
 ("the policy image is on latest", "IMAGE-PIN", sub(S + "image.lock", "policy.tag = 3.12-slim-bookworm", "policy.tag = latest"), "policy image", False),
 ("the policy service runs as root", "HARDENING", sub(CO, 'network_mode: "none"\n    restart: "no"\n    user: "10001:10001"', 'network_mode: "none"\n    restart: "no"\n    user: "0:0"'), "non-root", False),
 ("the policy service gets a writable root filesystem", "HARDENING", sub(CO, 'network_mode: "none"\n    restart: "no"\n    user: "10001:10001"\n    read_only: true', 'network_mode: "none"\n    restart: "no"\n    user: "10001:10001"\n    read_only: false'), "read_only must be true", False),
 ("the policy service writes the verdict somewhere else", "HARDENING", sub(CO, "/var/tmp/verdict", "/tmp/verdict"), "entrypoint must be", False),
 ("the runner mounts the verdict volume read-write", "HARDENING", sub(CO, "policy_verdict:/verdict:ro", "policy_verdict:/verdict"), "only the policy service may mount", False),
 ("the backup job mounts the verdict volume read-write", "HARDENING", sub(CO, 'pids_limit: 100\n    environment:\n      HOME: /tmp\n    tmpfs: ["/tmp"]\n    volumes:\n', 'pids_limit: 100\n    environment:\n      HOME: /tmp\n    tmpfs: ["/tmp"]\n    volumes:\n      - policy_verdict:/x\n'), "only the policy service may mount", False),
 ("the runner no longer waits for the policy service", "HARDENING", sub(CO, "      policy:\n        condition: service_completed_successfully\n", ""), "depends_on must be exactly", False),
 ("the runner waits for the policy service only until it starts", "HARDENING", sub(CO, "condition: service_completed_successfully", "condition: service_started"), "depends_on must be exactly", False),
 ("the policy service is renamed away", "HARDENING", sub(CO, "  policy:\n", "  policy2:\n"), "services must be exactly", False),
 ("runner acts as ops_admin", "RUNNER", append(SH + "migrate.sh", "bash /bootstrap/sql.sh ops_admin -Q x"), "only act as app_migrator", False),
 ("ledger insert after COMMIT", "RUNNER", sub(SH + "migrate.sh", "'COMMIT TRANSACTION;' 'GO'", "'GO'"), "COMMIT TRANSACTION", False),
 ("backup without CHECKSUM", "BACKUP", sub(SH + "backup.sh", "WITH CHECKSUM, COMPRESSION", "WITH COMPRESSION"), "CHECKSUM, COMPRESSION", False),
 ("backup as the administrator", "BACKUP", sub(SH + "backup.sh", "sql.sh app_backup", "sql.sh ops_admin"), "app_backup only", False),
 ("a probe deleted from the live script", "PROBE", sub(LIVE, "backup restore drill", "backup drill", True), "lacks the probe", False),
 ("the live-mutants lane shrinks", "PROBE", many(*[sub(MUTS, 'mutant "%s' % n, '# m "%s' % n) for n in ("TLS 1.1", "read-only role", "migrator granted", "app role granted", "app_rw made", "backup user", "monitor granted")]), "at least eight", False),
 ("a mutant that is not an anchored sub", "PROBE", append(MUTS, 'mutant "x" "y" rm -rf nothing'), "anchored", False),
 ("an unbounded wait in the live script", "LIVE-WAITS", append(LIVE, "while true; do sleep 1; done"), "without a DEADLINE", False),
 ("the licence gate moved below the trap", "LIVE-GATE", many(sub(LIVE, GATE_LINE + "\n", ""), sub(LIVE, "trap cleanup EXIT\n", "trap cleanup EXIT\n" + GATE_LINE + "\n")), "first statement after", False),
 ("compose calls without a timeout", "LIVE-WAITS", sub(LIVE, "DC() { timeout 420 ", "DC() { "), "timeout", False),
 ("README loses the production limit", "DOCS", sub(RM, "not licensed for production", "fine for anything"), "not licensed for production", False),
 ("README loses the isolation decision", "DOCS", sub(RM, "READ_COMMITTED_SNAPSHOT", "RCS", True), "READ_COMMITTED_SNAPSHOT", False),
 ("PRACTICES.md loses the NOLOCK section", "DOCS", sub(S + "PRACTICES.md", "NOLOCK", "no-lock", True), "NOLOCK", False),
 ("client guidance trusts the certificate", "CLIENT", sub(RM, "TrustServerCertificate=False", "TrustServerCertificate=True"), "TrustServerCertificate", False),
]

OC, OL, OR_, OT, RB, OREQ = S + "compose.observability.yml", S + "observability/image.lock", S + "observability/alerts/mssql.rules.yml", S + "observability/alerts/mssql.rules.test.yml", S + "observability/RUNBOOK.md", S + "observability/required-metrics.txt"
SQLSH, MIGSH, INITSH = SH + "sql.sh", SH + "migrate.sh", SH + "init.sh"
RED += [
 # --- the classifier is a grammar: each of the reviewer's four bypasses and their neighbours ---
 ("smuggled ALTER COLUMN after an unterminated ADD", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x2 int\nALTER TABLE app.customers ALTER COLUMN x2 tinyint;\n"), "second statement-starting keyword ALTER", False),
 ("smuggled ALTER INDEX ALL DISABLE", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x2 int\nALTER INDEX ALL ON app.customers DISABLE;\n"), "second statement-starting keyword ALTER", False),
 ("smuggled ALTER DATABASE", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x4 int\nALTER DATABASE app SET AUTO_SHRINK ON;\n"), "second statement-starting keyword ALTER", False),
 ("smuggled CREATE SYNONYM", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x5 int\nCREATE SYNONYM app.l FOR migrations.ledger;\n"), "second statement-starting keyword CREATE", False),
 ("a statement without its semicolon", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x2 int\n"), "must end with `;`", False),
 ("a sqlcmd shell escape inside a statement", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x3 int\n!! touch /tmp/pwn\n;\n"), "`!!`", False),
 ("a sqlcmd :r include", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x3 int\n:r /run/secrets/mssql_sa_password\n;\n"), "directive", False),
 ("a sqlcmd variable inside a view string", "MIGRATION", mig(6, "GO\nCREATE VIEW app.v_leak AS SELECT N'$(SQLCMDPASSWORD)' AS p FROM app.customers;\nGO\n"), "`$(`", False),
 ("a sqlcmd variable inside a comment", "MIGRATION", mig(6, "-- $(SQLCMDPASSWORD)\nALTER TABLE app.customers ADD x2 int;\n"), "`$(`", False),
 ("GO with a count", "MIGRATION", mig(6, "GO 5\nALTER TABLE app.customers ADD x2 int;\n"), "GO must stand alone", False),
 ("GO with trailing text", "MIGRATION", mig(6, "GO -- x\nALTER TABLE app.customers ADD x2 int;\n"), "GO must stand alone", False),
 ("a view over the ledger (ownership chain)", "MIGRATION", mig(6, "GO\nCREATE VIEW app.v_ledger AS SELECT version, checksum FROM migrations.ledger;\nGO\n"), "two-part app", False),
 ("a view over the sys catalog", "MIGRATION", mig(6, "GO\nCREATE VIEW app.v_who AS SELECT name, type FROM sys.database_principals;\nGO\n"), "two-part app", False),
 ("a view over INFORMATION_SCHEMA", "MIGRATION", mig(6, "GO\nCREATE VIEW app.v_cols AS SELECT TABLE_NAME AS t FROM INFORMATION_SCHEMA.COLUMNS;\nGO\n"), "two-part app", False),
 ("a view with a three-part name", "MIGRATION", mig(6, "GO\nCREATE VIEW app.v_x AS SELECT c.customer_id AS id FROM app.dbo.customers AS c;\nGO\n"), "three-part", False),
 ("a view through OPENROWSET", "MIGRATION", mig(6, "GO\nCREATE VIEW app.v_r AS SELECT a.x AS x FROM OPENROWSET('SQLNCLI', 'x', 'SELECT 1') AS a;\nGO\n"), "OPENROWSET", False),
 ("a non-ASCII look-alike in code", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x2 іnt;\n"), "non-ASCII", False),
 ("an unterminated block comment", "MIGRATION", mig(6, "/* open\nALTER TABLE app.customers ADD x2 int;\n"), "unterminated", False),
 ("a view not alone in its batch", "MIGRATION", mig(6, "CREATE VIEW app.v_a AS SELECT c.customer_id AS id FROM app.customers AS c;\n"), "only statement of its batch", False),
 ("SELECT INTO", "MIGRATION", mig(6, "SELECT customer_id INTO app.copy FROM app.customers;\n"), "INTO is not allowed", False),
 ("ALTER DATABASE as its own statement", "MIGRATION", mig(6, "ALTER DATABASE app SET AUTO_SHRINK ON;\n"), "not on the allowlist", False),
 ("a NONCLUSTERED primary key is a heap", "SCHEMA", mig(6, "CREATE TABLE app.h (id int NOT NULL, CONSTRAINT pk_h PRIMARY KEY NONCLUSTERED (id));\n"), "no clustered index", False),
 ("a stray heap marker excuses nothing", "SCHEMA", mig(6, "-- heap: nothing follows this\nALTER TABLE app.customers ADD x2 int;\n"), "excuses nothing", False),
 # --- sa, TLS, client, runner ---
 ("an extra sa login in init.sh", "SA-DISABLED", sub(INITSH, "exec bash /bootstrap/migrate.sh", "bash /bootstrap/sql.sh sa -Q 'SELECT 1'\nexec bash /bootstrap/migrate.sh"), "sa principal appears", False),
 ("sa through a shell variable in init.sh", "SA-DISABLED", sub(INITSH, "exec bash /bootstrap/migrate.sh", "A=sa; sq $A -Q 'SELECT 1'\nexec bash /bootstrap/migrate.sh"), "sa principal appears", False),
 ("sa chosen by -U in migrate.sh", "SA-DISABLED", sub(MIGSH, 'echo "migrate: $applied applied', 'sqlcmd_x -U sa; echo "migrate: $applied applied'), "-U / SQLCMDUSER", False),
 ("sql.sh stops refusing sa", "SA-DISABLED", sub(SQLSH, '[ "$allow_sa" = 1 ] || ', ''), "must refuse the sa principal", False),
 ("sql.sh optional encryption (-N o)", "TLS", sub(SQLSH, "-N -U", "-N o -U"), "sql.sh must call", False),
 ("sql.sh drops -N", "TLS", sub(SQLSH, " -N -U", " -U"), "sql.sh must call", False),
 ("README Encrypt = False", "CLIENT", append(RM, "Local shortcut: `Encrypt = False`."), "never suggest", False),
 ("README TrustServerCertificate = 1", "CLIENT", append(RM, "Or `TrustServerCertificate = 1`."), "never suggest", False),
 ("README loses TrustServerCertificate=False", "CLIENT", sub(RM, "Encrypt=True;TrustServerCertificate=False;", "Encrypt=True;"), "client guidance", False),
 ("sql.sh loses -x", "RUNNER", sub(SQLSH, "SUBST=(-x);", "SUBST=();"), "must pass -x", False),
 ("migrate.sh turns substitution on", "RUNNER", sub(MIGSH, 'if out=$(bash "$boot/sql.sh"', 'if out=$(bash "$boot/sql.sh" --subst'), "may pass", False),
 ("migrate.sh echoes the server's error text", "RUNNER", sub(MIGSH, 'echo "migrate: $applied applied, ${#files[@]} total"', 'echo "migrate: $applied applied, ${#files[@]} total"; echo "$out"'), "echoes the server", False),
 ("migrate.sh loses the directive refusal", "RUNNER", sub(MIGSH, "grep -qE", "grep -qF"), "refuse client directives", False),
 # --- ledger owner ---
 ("migrations schema owned by dbo again", "OWNER", sub(LED, "CREATE SCHEMA migrations AUTHORIZATION mig_owner", "CREATE SCHEMA migrations AUTHORIZATION dbo"), "mig_owner", False),
 ("mig_owner gets a grant", "OWNER", append(R30, "GRANT SELECT ON SCHEMA::app TO mig_owner;"), "mig_owner", False),
 # --- observability ---
 ("an alert on a metric nobody defines", "METRICS", sub(OR_, "mssql_unencrypted_connections > 0", "mssql_bogus_metric > 0"), "not in required-metrics.txt", False),
 ("a required metric no alert uses", "METRICS", append(OREQ, "mssql_orphan_thing   # no reason"), "used by no alert", False),
 ("a required metric the collector does not define", "METRICS", sub(OREQ, "mssql_connections ", "mssql_connections_x "), "not defined by mssql.collector.yml", False),
 ("an alert without its firing test", "ALERT-TEST", sub(OT, "alertname: MssqlDown", "alertname: MssqlDownX"), "no test where it fires", False),
 ("a case whose exp_alerts is omitted", "ALERT-TEST", sub(OT, "        exp_alerts: []\n", "        exp_alerts: []\n      - eval_time: 1m\n        alertname: MssqlDown\n"), "the alert_rule_test for MssqlDown has no exp_alerts value", False),
 ("a case whose exp_alerts is bare", "ALERT-TEST", sub(OT, "        exp_alerts: []\n", "        exp_alerts: []\n      - eval_time: 1m\n        alertname: MssqlDown\n        exp_alerts:\n"), "the alert_rule_test for MssqlDown has no exp_alerts value", False),
 ("a case whose exp_alerts is null", "ALERT-TEST", sub(OT, "        exp_alerts: []\n", "        exp_alerts: []\n      - eval_time: 1m\n        alertname: MssqlDown\n        exp_alerts: null\n"), "the alert_rule_test for MssqlDown has no exp_alerts value", False),
 ("a case whose exp_alerts is ~", "ALERT-TEST", sub(OT, "        exp_alerts: []\n", "        exp_alerts: []\n      - eval_time: 1m\n        alertname: MssqlDown\n        exp_alerts: ~\n"), "the alert_rule_test for MssqlDown has no exp_alerts value", False),
 ("a firing entry with the wrong severity", "ALERT-TEST", sub(OT, "exp_labels:\n              instance: a\n              job: mssql\n              severity: critical\n", "exp_labels:\n              instance: a\n              job: mssql\n              severity: warning\n"), "does not carry the rule's severity in exp_labels", False),
 ("a firing entry with exp_labels omitted", "ALERT-TEST", sub(OT, "exp_labels:\n              instance: a\n              job: mssql\n              severity: critical\n", ""), "does not carry the rule's severity in exp_labels", False),
 ("a firing entry with exp_labels null", "ALERT-TEST", sub(OT, "exp_labels:\n              instance: a\n              job: mssql\n              severity: critical\n", "exp_labels: null\n"), "does not carry the rule's severity in exp_labels", False),
 ("a firing entry with exp_labels ~", "ALERT-TEST", sub(OT, "exp_labels:\n              instance: a\n              job: mssql\n              severity: critical\n", "exp_labels: ~\n"), "does not carry the rule's severity in exp_labels", False),
 ("a firing entry for an alert with no rule", "ALERT-TEST", sub(OT, "alertname: MssqlDown\n        exp_alerts: []\n", "alertname: MssqlDown\n        exp_alerts: []\n      - eval_time: 10m\n        alertname: GhostAlert\n        exp_alerts:\n          - exp_labels:\n              severity: critical\n"), "exp_alerts names an alert with no rule: GhostAlert", False),
 ("an alert whose runbook anchor is gone", "RUNBOOK", sub(RB, "## mssqlquerystoreoff", "## querystoreoff"), "runbook anchor", False),
 ("observability image on latest", "IMAGE-PIN", sub(OL, "prometheus.tag = v3.16.0", "prometheus.tag = latest"), "prometheus", False),
 ("overlay image drifts from the lock", "IMAGE-PIN", sub(OC, "prometheus:v3.16.0@", "prometheus:v3.15.0@"), "overlay prometheus image", False),
 ("overlay writable root filesystem", "HARDENING", sub(OC, "    read_only: true\n", "    read_only: false\n"), "overlay", False),
 ("overlay publishes a port", "PORTS", sub(OC, '    network_mode: "service:sqlserver"\n', '    network_mode: "service:sqlserver"\n    ports: ["9090:9090"]\n'), "publishes a port", False),
 ("overlay carries a credential variable", "SECRETS", sub(OC, '    user: "65534:65534"\n', '    user: "65534:65534"\n    environment: {MSSQL_SA_PASSWORD: x}\n'), "credential", False),
 ("an unlisted file in observability", "TREE", write(S + "observability/extra.yml", "x: 1\n"), "allowlist", False),
 ("a live mutant that names no expected observation", "PROBE", sub(MUTS, 'mutant "TLS 1.1 allowed" "TLS 1.1 is refused" sub', 'mutant "TLS 1.1 allowed" sub'), "must name the observation", False),
 ("README no longer opens with the licence", "DOCS", sub(RM, "## Licence and edition: read before you use it", "## Overview"), "FIRST section", False),
]

OKS = [
 ("ordinary: a quiet case written exp_alerts: [ ]", sub(OT, "exp_alerts: []", "exp_alerts: [ ]", True)),
 ("ordinary: a quiet case with a trailing comment", sub(OT, "exp_alerts: []", "exp_alerts: []  # quiet", True)),
 ("ordinary: a firing list under a key with a comment", sub(OT, "exp_alerts:\n", "exp_alerts: # fires\n", True)),
 ("ordinary: a new table migration", mig(6, "CREATE TABLE app.notes (note_id bigint IDENTITY(1,1) NOT NULL, body nvarchar(400) NOT NULL, CONSTRAINT pk_notes PRIMARY KEY CLUSTERED (note_id));\n")),
 ("ordinary: a new column migration", mig(6, "ALTER TABLE app.orders ADD note nvarchar(100) NULL;\n")),
 ("ordinary: a new index migration", mig(6, "CREATE NONCLUSTERED INDEX ix_orders_status ON app.orders (status, created_at DESC) INCLUDE (total_amount);\n")),
 ("ordinary: lowercase keywords and brackets", mig(6, "create table [app].[lower_t] ([id] int not null, constraint [pk_lower_t] primary key clustered ([id]));\n")),
 ("ordinary: a comment that mentions NOLOCK and SELECT *", append(S + "queries/orders_by_customer.sql", "-- never use NOLOCK or SELECT * here")),
 ("ordinary: a bigger data file", sub(D20, "SIZE = 256MB", "SIZE = 512MB")),
 ("ordinary: a bigger Query Store", sub(D20, "MAX_STORAGE_SIZE_MB = 256", "MAX_STORAGE_SIZE_MB = 512")),
 ("ordinary: a smaller memory limit", sub(CF, "memorylimitmb = 2048", "memorylimitmb = 1536")),
 ("ordinary: more cpus for the server", sub(CO, "    cpus: 2\n", "    cpus: 3\n")),
 ("ordinary: a new query file", write(S + "queries/customers_by_email.sql", "SELECT c.customer_id, c.email FROM app.customers AS c WHERE c.email = @email;\n")),
 ("ordinary: COUNT(*) in a new view", mig(6, "GO\nCREATE VIEW app.status_counts AS SELECT o.status AS status, COUNT(*) AS n FROM app.orders AS o GROUP BY o.status;\n")),
]

OKS += [
 ("ordinary: a heap with its stated reason", mig(6, "-- heap: staging rows are loaded once and scanned whole\nCREATE TABLE app.stage (id int NOT NULL, CONSTRAINT pk_stage PRIMARY KEY NONCLUSTERED (id));\n")),
 ("ordinary: a nested comment and a join view", mig(6, "/* outer /* inner */ still a comment */\nGO\nCREATE VIEW app.v_j AS SELECT c.customer_id AS id, o.status AS s FROM app.customers AS c INNER JOIN app.orders AS o ON o.customer_id = c.customer_id;\nGO\n")),
 ("ordinary: one added column", mig(6, "ALTER TABLE app.customers ADD nickname nvarchar(40) NULL;\n")),
]

CO2 = S + "observability/mssql.collector.yml"
def view(body): return mig(6, "GO\n" + body + "\nGO\n")
RED += [
 # --- round 3: the control-character directive, the column tail, every table source, caller-checked opt-outs ---
 ("a vertical tab leads a :r directive", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x int\n\x0b:r /run/secrets/mssql_sa_password\n;\n"), "control or line-separator", False),
 ("a form feed leads a :r directive", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x int\n\x0c:r /run/secrets/mssql_sa_password\n;\n"), "control or line-separator", False),
 ("a NUL leads a :r directive", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x int\n\x00:r /run/secrets/mssql_sa_password\n;\n"), "control or line-separator", False),
 ("a bare CR leads a :r directive", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x int\r:r /run/secrets/mssql_sa_password\n;\n"), "bare CR", False),
 ("a Unicode line separator", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x int :r /x\n;\n"), "control or line-separator", False),
 ("a BOM in the middle of a file", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x int﻿;\n"), "control or line-separator", False),
 ("a colon token that is not ::", "MIGRATION", mig(6, "ALTER TABLE app.customers ADD x int NULL : y;\n"), "`:` token", False),
 ("free tokens in a column tail", "SCHEMA", mig(6, "ALTER TABLE app.customers ADD x int NULL foo bar baz qux;\n"), "not allowed after the type", False),
 ("a computed column", "SCHEMA", mig(6, "ALTER TABLE app.customers ADD c AS (1);\n"), "type as is not on the allowlist", False),
 ("a DEFAULT naming an unlisted function", "SCHEMA", mig(6, "ALTER TABLE app.customers ADD x int NULL DEFAULT OBJECT_ID(N'x');\n"), "DEFAULT function", False),
 ("a CHECK naming an unlisted function", "SCHEMA", mig(6, "ALTER TABLE app.customers ADD CONSTRAINT ck_x CHECK (OBJECT_ID(N'migrations.ledger') IS NOT NULL);\n"), "contains the function", False),
 ("a foreign key into the ledger", "SCHEMA", mig(6, "ALTER TABLE app.customers ADD CONSTRAINT fk_l FOREIGN KEY (customer_id) REFERENCES migrations.ledger (version);\n"), "must REFERENCES app", False),
 ("a view with a comma join into msdb", "MIGRATION", view("CREATE VIEW app.v AS SELECT c.customer_id AS id FROM app.customers AS c, msdb..backupset AS b;"), "after a table source", False),
 ("a view with a comma join into sysobjects", "MIGRATION", view("CREATE VIEW app.v AS SELECT c.customer_id AS id FROM app.customers AS c, sysobjects AS o;"), "after a table source", False),
 ("a view with CROSS APPLY fn_dblog", "MIGRATION", view("CREATE VIEW app.v AS SELECT c.customer_id AS id FROM app.customers AS c CROSS APPLY fn_dblog(NULL, NULL) AS l;"), "APPLY is not allowed", False),
 ("a view with an alias spelled app", "MIGRATION", view("CREATE VIEW app.v AS SELECT app.name AS n FROM app.customers AS c, sysusers AS app;"), "after a table source", False),
 ("a view with UNION into sysusers", "MIGRATION", view("CREATE VIEW app.v AS SELECT c.email AS n FROM app.customers AS c UNION SELECT name FROM sysusers;"), "two-part app", False),
 ("a view with a function off the allowlist", "MIGRATION", view("CREATE VIEW app.v AS SELECT OBJECT_ID(N'x') AS n FROM app.customers AS c;"), "not on the view allowlist", False),
 ("a view with a table hint", "MIGRATION", view("CREATE VIEW app.v AS SELECT c.customer_id AS id FROM app.customers AS c WITH (TABLOCKX);"), "WITH", False),
 ("export SQLSH_ with a split name in migrate.sh", "RUNNER", sub(MIGSH, "set -uo pipefail", 'set -uo pipefail\nexport SQLSH_SUB""ST=1'), "SQLSH_", False),
 ("declare -x with a split name in lib.sh", "RUNNER", append(SH + "lib.sh", 'declare -x "SQLSH_ALLOW"_SA=1'), "SQLSH_", False),
 ("--subst passed by the backup script", "RUNNER", append(SH + "backup.sh", "bash /bootstrap/sql.sh --subst app_backup -Q x"), "may pass", False),
 ("--allow-sa passed by migrate.sh", "RUNNER", sub(MIGSH, 'if out=$(bash "$boot/sql.sh" app_migrator', 'if out=$(bash "$boot/sql.sh" --allow-sa app_migrator'), "may pass", False),
 ("sql.sh stops reading its caller", "RUNNER", sub(SQLSH, "/proc/$PPID/cmdline", "/proc/self/cmdline"), "by CALLER", False),
 ("init.sh passes --subst to a non-bootstrap file", "RUNNER", sub(INITSH, "sq ops_admin -i /bootstrap/20-database.sql", "sq --subst ops_admin -i /bootstrap/20-database.sql"), "variable substitution is allowed only", False),
 ("the collector runs EXEC", "METRICS", sub(CO2, "FROM sys.dm_exec_connections WHERE encrypt_option", "FROM sys.dm_exec_connections EXEC('x') WHERE encrypt_option"), "a query uses EXEC", False),
 ("the collector reads msdb", "METRICS", sub(CO2, "FROM sys.databases WHERE database_id > 4", "FROM msdb.sys.databases WHERE database_id > 4"), "msdb", False),
 ("README drops the live-lane statement", "DOCS", sub(RM, "the live lane has never been executed; it is owner-run; hermetic acceptance only.", "the live lane is fine."), "first section must say", False),
]
OKS += [
 ("ordinary: a column with a named DEFAULT", mig(6, "ALTER TABLE app.customers ADD score int NOT NULL CONSTRAINT df_customers_score DEFAULT 0;\n")),
 ("ordinary: a CRLF migration", write(S + "migrations/0006_x_6.sql", "SET XACT_ABORT ON;\r\nALTER TABLE app.customers ADD tagline nvarchar(80) NULL;\r\n")),
 ("ordinary: a view with an explicit join and an aliased table", view("CREATE VIEW app.v_pairs AS SELECT c.customer_id AS id, COUNT(*) AS n FROM app.customers AS c LEFT JOIN app.orders AS o ON o.customer_id = c.customer_id GROUP BY c.customer_id;")),
]

MS15, CALLER = SH + "15-msdb.sql", SH + "caller.sh"
def drop_migrations(root):
    d = os.path.join(root, S, "migrations")
    for f in os.listdir(d):
        if f.endswith(".sql"): os.unlink(os.path.join(d, f))
def write_bytes(rel, b):
    def f(root): open(os.path.join(root, rel), "wb").write(b)
    return f
POLICY = S + "bootstrap/migration_policy.py"
RED += [
 # --- the policy's self-errors reach the check as findings (the check imports the same classify_dir)
 ("no migration at all", "MIGRATION", drop_migrations, "P-SELF", False),
 ("an undecodable migration", "MIGRATION", write_bytes(S + "migrations/0006_x.sql", b"SET XACT_ABORT ON;\n-- \xff\xfe\n"), "P-SELF", False),
 ("the classifier returns an empty verdict", "MIGRATION", sub(POLICY, "    return out, [f for _, f in files]", "    return [], []"), "no migration at all", False),
]
RED += [
 # --- round 4: the msdb grant, the backup-age alert, the exact caller check ---
 ("the monitor msdb grant is missing", "ROLE", sub(MS15, "GRANT SELECT ON OBJECT::dbo.backupset TO monitor;", ""), "15-msdb.sql must hold exactly", False),
 ("an extra msdb grant", "ROLE", append(MS15, "GRANT SELECT ON OBJECT::dbo.backupdevice TO monitor;"), "15-msdb.sql must hold exactly", False),
 ("monitor joins an msdb role", "ROLE", append(MS15, "ALTER ROLE db_datareader ADD MEMBER monitor;"), "15-msdb.sql must hold exactly", False),
 ("msdb mentioned in the roles file", "ROLE", append(R30, "-- msdb"), "only 15-msdb.sql may", False),
 ("the collector reads another msdb table", "METRICS", sub(CO2, "msdb.dbo.backupset AS b", "msdb.dbo.backupfile AS b"), "outside the one pinned exception", False),
 ("the backup alert has no firing test", "ALERT-TEST", sub(OT, "alertname: MssqlBackupStale", "alertname: MssqlBackupStaleX", True), "MssqlBackupStale has no test where it fires", False),
 ("the backup alert drops its absent() arm", "ALERT-ABSENT", sub(OR_, ' or absent(mssql_backup_age_hours{db="app"})', ""), "MssqlBackupStale: expr must keep an", False),
 ("the backup alert's absent() arm watches another metric", "ALERT-ABSENT", sub(OR_, 'or absent(mssql_backup_age_hours{db="app"})', 'or absent(up{job="mssql"})'), "MssqlBackupStale: expr must keep an", False),
 ("the backup alert's absent() arm is only in a YAML comment", "ALERT-ABSENT", sub(OR_, ' or absent(mssql_backup_age_hours{db="app"})', '  # or absent(mssql_backup_age_hours{db="app"})'), "MssqlBackupStale: expr must keep an", False),
 ("the backup alert silences its absent() arm with unless", "ALERT-ABSENT", sub(OR_, 'or absent(mssql_backup_age_hours{db="app"})', 'or absent(mssql_backup_age_hours{db="app"}) unless up{job="mssql"} == 1'), "MssqlBackupStale: expr must keep an", False),
 ("the backup alert is removed", "ALERT-TEST", sub(OR_, "      - alert: MssqlBackupStale", "      - alert: MssqlBackupStaleRenamed"), "alert MssqlBackupStale is required", False),
 ("the backup metric loses its required line", "METRICS", sub(OREQ, "mssql_backup_age_hours ", "mssql_backup_age_hours_x "), "not defined by mssql.collector.yml", False),
 ("the caller check becomes a glob", "RUNNER", sub(CALLER, 'case "$flag:$2" in', 'case "$flag:$2" in\n    --subst:*/bootstrap/init.sh*) return 0;;'), "caller_ok --subst", False),
 ("the caller check accepts any interpreter", "RUNNER", sub(CALLER, "bash|/bin/bash|/usr/bin/bash", "*"), "caller_ok --subst", False),
 ("the caller check accepts extra fields", "RUNNER", sub(CALLER, '[ "$#" -eq 2 ] || return 1', ":"), "caller_ok --subst", False),
 ("the caller check refuses a real caller", "RUNNER", sub(CALLER, "--allow-sa:/bootstrap/sa-probe.sh", "--allow-sa:/bootstrap/sa-probe2.sh"), "must accept", False),
 ("the msdb live probe is deleted", "PROBE", sub(LIVE, "monitor's msdb grant", "monitors msdb grant", True), "monitor's msdb grant", False),
]

# THE registry: one list, counted by SELFTEST_COUNT_ONLY and iterated by the run. (label, kind, name, rule, mutation, message fragment)
# kind: red | green | control | meta | assembled (a green case on a tree without module.json: its batch row carries 0). A red case's label is "<RULE> <name>"; every other label is its name.
def foreign_mut(d):   # foreign scripts in the shared root scripts/ directory, in an ASSEMBLED-like tree (no module.json): offending shapes must not turn the unit red
    drop_module_json(d)
    open(os.path.join(d, "scripts", "redis-foreign.sh"), "w").write("docker compose up -d\n" + "DB_PASS" + "WORD=" + PWV + "\n/opt/mssql-tools18/bin/sqlcmd -C -Q 'SELECT * FROM t WITH (NOLOCK)'\nGRANT CONTROL TO x\nwhile true; do sleep 1; done\n")
    os.makedirs(os.path.join(d, "scripts", "tests"), exist_ok=True); open(os.path.join(d, "scripts", "tests", "redis-foreign-selftest.sh"), "w").write("docker compose down\n")
def repoyaml_mut(d):
    drop_module_json(d)
    open(os.path.join(d, "repo.yaml"), "w").write('units:\n  - id: "catalog"\n    kind: "service"\n    language: "go"\n    path: "catalog"\n  - id: "sqlserver"\n    path: "sqlserver"\n    kind: "database"\n    language: "sqlserver"\n')
# ---- the policy CLI and its callers: each case is (name, run) where run(mutate) -> True when the behaviour is right. A case PASSES when run(False) is True
# AND run(True) is False: the mutant is a temp copy of the file with ONE named edit, asserted to have changed it (a vacuous edit fails the case).
import tempfile
def pol_copy(tag, edits):
    d = tempfile.mkdtemp(prefix="pol_" + tag, dir=T); src = os.path.join(MOD, S, "bootstrap", "migration_policy.py")
    t = open(src, encoding="utf-8").read(); t0 = t
    for old, new in edits:
        if t.count(old) != 1: print("FAIL pol edit anchor not unique (%d): %r" % (t.count(old), old)); sys.exit(1)
        t = t.replace(old, new)
    if edits and t == t0: print("FAIL pol edit changed nothing"); sys.exit(1)
    open(os.path.join(d, "migration_policy.py"), "w", encoding="utf-8").write(t); return d
def expect_verdict(d, md):
    """the verdict a correct policy writes for md: its own file's sha256, then sha256 + name per migration (hashed from the files' bytes)"""
    me = hashlib.sha256(open(os.path.join(d, "migration_policy.py"), "rb").read()).hexdigest()
    return "%s  migration_policy.py\n" % me + "".join("%s  %s\n" % (hashlib.sha256(open(os.path.join(md, f), "rb").read()).hexdigest(), f) for f in sorted(os.listdir(md)) if f.endswith(".sql"))
def pol_case(tag, setup, pre, mut, rc, text):
    """runs the real policy CLI (`--verdict`) over a copy of the migrations with a STALE verdict already in place: exit code, message, and the verdict itself
    (exit 0: exactly the expected content and no temp file; any other exit: no verdict at all, so the stale one is gone)"""
    def run(mutate):
        d = pol_copy(tag, pre + (mut if mutate else []))
        md = os.path.join(d, "mig"); shutil.copytree(os.path.join(MOD, S, "migrations"), md); setup(md)
        vf = os.path.join(d, "verdict"); open(vf, "w").write("stale verdict of an earlier run\n")
        r = subprocess.run(["python3", "-I", os.path.join(d, "migration_policy.py"), "--verdict", md, vf], capture_output=True, text=True, timeout=60)
        if r.returncode != rc or text not in (r.stdout + r.stderr): return False
        if rc == 0: return os.path.exists(vf) and open(vf).read() == expect_verdict(d, md) and not os.path.exists(vf + ".tmp")
        return not os.path.exists(vf)
    return run
def s_none(md): pass
def s_col(line):
    """0006 = the reviewed exploit shape: a table whose column line is `line` (a client command word at the start of a raw line)"""
    def f(md): open(os.path.join(md, "0006_x.sql"), "w", newline="").write("SET XACT_ABORT ON;\nCREATE TABLE app.t_x (\n  id bigint NOT NULL,\n%s\n  CONSTRAINT pk_t_x PRIMARY KEY CLUSTERED (id)\n);\n" % line)
    return f
def s_raw(body):
    def f(md): open(os.path.join(md, "0006_x.sql"), "w", newline="").write(body)
    return f
WORDS = '("reset", "ed", "quit", "exit")'
def drop_word(w): return [("CLIENT_WORDS = " + WORDS, "CLIENT_WORDS = " + WORDS.replace('"%s", ' % w, "").replace(', "%s"' % w, ""))]
def s_empty(md):
    for f in os.listdir(md):
        if f.endswith(".sql"): os.unlink(os.path.join(md, f))
def s_bad(md): open(os.path.join(md, "0006_x.sql"), "wb").write(b"SET XACT_ABORT ON;\n-- \xff\n")
def s_dir(md): os.mkdir(os.path.join(md, "0006_x.sql"))
def s_finding(md): open(os.path.join(md, "0006_x.sql"), "w").write("SET XACT_ABORT ON;\nDROP TABLE app.customers;\n")
FAULT_MIG = [("    out = []\n    control_findings(text, where, out)\n", "    out = []\n    raise IndexError('injected')\n")]
FAULT_RECEIPT = [("def verdict_text(digests, names):\n", "def verdict_text(digests, names):\n    raise IndexError('injected')\n")]
EXC_MIG = [("        try: out += classify_migration(text, f)\n        except Exception as e:", "        try: out += classify_migration(text, f)\n        except ZeroDivisionError as e:")]
EXC_MAIN = [("        except Exception as e:  # noqa: BLE001\n            print(\"FAIL POLICY", "        except ZeroDivisionError as e:  # noqa: BLE001\n            print(\"FAIL POLICY")]
def live_case(n):
    """the live script's `pol || ...` lines, run with a fake policy service exiting n: the line must stop the script (never reach the marker)"""
    def run(mutate):
        src = open(os.path.join(MOD, "scripts", "sqlserver-live.sh"), encoding="utf-8").read().split("\n")
        ls = [l for l in src if l.startswith("pol ||")]
        if len(ls) < 4: return False
        for l in ls:
            if mutate: l = re.sub(r"\s*\|\|\s*\{[^}]*\}", "", l, count=1)
            snippet = "pol() { return %d; }\n%s\necho REACHED\n" % (n, l)
            r = subprocess.run(["bash", "-c", snippet], capture_output=True, text=True, timeout=20)
            if "REACHED" in r.stdout or r.returncode == 0: return False
        return True
    return run
# ---- the RUNNER, driven for real: the shipped migrate.sh (two path assignments pointed at scratch dirs) over scratch migrations, a verdict written by the REAL policy,
# and a FAKE sql.sh that records every call (no server, no docker). A case passes when the right behaviour holds on the shipped runner AND fails on its mutant.
FAKE_SQL = """#!/usr/bin/env bash
# fake client: count every call; on `-i FILE` keep a copy of what would be sent; FAKE_SWAP="NAME:TEXT" rewrites that migration at the FIRST call (a swap between the policy run and the send)
echo "$*" >>"$FAKE_DIR/calls"
if [ -n "${FAKE_SWAP:-}" ] && [ ! -e "$FAKE_DIR/swapped" ]; then : >"$FAKE_DIR/swapped"; printf '%s\\n' "${FAKE_SWAP#*:}" >"$MIGRATIONS_DIR/${FAKE_SWAP%%:*}"; fi
case " $* " in *" -Q "*) if [ -n "${FAKE_REWRITE:-}" ] && [ ! -e "$FAKE_DIR/rewritten" ]; then : >"$FAKE_DIR/rewritten"; printf '%s\\n' "${FAKE_REWRITE#*:}" >"$MIGRATIONS_DIR/${FAKE_REWRITE%%:*}"; fi;; esac
while [ "$#" -gt 0 ]; do [ "$1" = -i ] && { cat -- "$2" >>"$FAKE_DIR/sent"; break; }; shift; done
exit 0
"""
def run_policy(d, md, vf):
    return subprocess.run(["python3", "-I", os.path.join(d, "boot", "migration_policy.py"), "--verdict", md, vf], capture_output=True, text=True, timeout=60)
def runner_case(tag, setup, edits, want_rc0, text, calls, swap=None, env_extra=None, sent_absent=None):
    """setup(d, md, vf) after the real policy ran (the verdict exists iff the policy accepted); edits: the mutant's (old, new) pairs on a copy of migrate.sh.
    Right behaviour: exit status (0 iff want_rc0), `text` in the output, exactly `calls` fake-client calls (None: at least one), `sent_absent` never sent."""
    def run(mutate):
        d = tempfile.mkdtemp(prefix="run_" + tag, dir=T)
        for sub_ in ("boot", "vol", "fake"): os.mkdir(os.path.join(d, sub_))
        shutil.copy(os.path.join(MOD, S, "bootstrap", "migration_policy.py"), os.path.join(d, "boot", "migration_policy.py"))
        md = os.path.join(d, "mig"); shutil.copytree(os.path.join(MOD, S, "migrations"), md)
        open(os.path.join(d, "boot", "sql.sh"), "w").write(FAKE_SQL)
        vf = os.path.join(d, "vol", "verdict")
        src = open(os.path.join(MOD, S, "bootstrap", "migrate.sh"), encoding="utf-8").read()
        anchor = "boot=/bootstrap; verdict=/verdict/verdict"
        if src.count(anchor) != 1: print("FAIL runner anchor %r not unique" % anchor); sys.exit(1)
        ms = src.replace(anchor, "boot=%s; verdict=%s" % (os.path.join(d, "boot"), vf))
        if mutate:
            for old, new in edits:
                if ms.count(old) != 1: print("FAIL runner mutation anchor not unique (%d): %r" % (ms.count(old), old)); sys.exit(1)
                ms = ms.replace(old, new)
            if ms == src.replace(anchor, "boot=%s; verdict=%s" % (os.path.join(d, "boot"), vf)): print("FAIL runner mutation changed nothing"); sys.exit(1)
        rp = os.path.join(d, "migrate.sh"); open(rp, "w").write(ms)
        if subprocess.run(["bash", "-n", rp], capture_output=True).returncode != 0: print("FAIL harness: the mutated runner does not parse (%s)" % tag); sys.exit(1)
        r0 = run_policy(d, md, vf); setup(d, md, vf)
        env = dict(os.environ, MIGRATIONS_DIR=md, FAKE_DIR=os.path.join(d, "fake"), TMPDIR=os.path.join(d, "vol"), **(env_extra or {}))
        if swap: env["FAKE_SWAP"] = swap
        r = subprocess.run(["bash", rp], capture_output=True, text=True, timeout=60, env=env)
        out = r.stdout + r.stderr
        if r.returncode in (126, 127) or "syntax error" in out or "unbound variable" in out: print("FAIL harness: the runner crashed (%s): %s" % (tag, out[:200])); sys.exit(1)
        cf = os.path.join(d, "fake", "calls"); n = len(open(cf).read().splitlines()) if os.path.exists(cf) else 0
        sent = open(os.path.join(d, "fake", "sent")).read() if os.path.exists(os.path.join(d, "fake", "sent")) else ""
        if (r.returncode == 0) != want_rc0 or text not in out: return False
        if calls is None and n == 0: return False
        if calls is not None and n != calls: return False
        return not (sent_absent and sent_absent in sent)
    return run
def r_none(d, md, vf): pass
def forge(body):
    """a verdict a hostile or buggy policy could have written for a file the runner's own directive grep must still refuse: right policy hash, right file hashes"""
    def f(d, md, vf):
        open(os.path.join(md, "0006_x.sql"), "w", newline="").write(body)
        me = hashlib.sha256(open(os.path.join(d, "boot", "migration_policy.py"), "rb").read()).hexdigest()
        open(vf, "w").write("%s  migration_policy.py\n" % me + "".join("%s  %s\n" % (hashlib.sha256(open(os.path.join(md, x), "rb").read()).hexdigest(), x) for x in sorted(os.listdir(md)) if x.endswith(".sql")))
    return f
def r_finding(d, md, vf): s_finding(md); os.unlink(vf) if os.path.exists(vf) else None; run_policy(d, md, vf)   # the policy refuses: it leaves no verdict
def r_bad(d, md, vf): s_bad(md); run_policy(d, md, vf)
def r_empty(d, md, vf): s_empty(md); run_policy(d, md, vf)
def r_empty_verdict(d, md, vf): open(vf, "w").close()
def r_no_policy_file(d, md, vf): os.unlink(os.path.join(d, "boot", "migration_policy.py"))
def r_other_policy(d, md, vf): open(os.path.join(d, "boot", "migration_policy.py"), "a").write("# a different policy file\n")
def r_drop_last_line(d, md, vf): ls = open(vf).read().splitlines(); open(vf, "w").write("\n".join(ls[:-1]) + "\n")
def r_extra_line(d, md, vf): open(vf, "a").write("%s  0006_not_here.sql\n" % ("a" * 64))
def r_malformed(d, md, vf): open(vf, "a").write("not a verdict line\n")
def r_edit_last(d, md, vf): open(os.path.join(md, "0005_customer_order_totals.sql"), "a").write("-- edited after the policy ran\n")
def r_unlisted_file(d, md, vf): open(os.path.join(md, "0006_x.sql"), "w").write("SET XACT_ABORT ON;\n")
SET_OFF = [('[ "${vnames[*]-}" = "${files[*]}" ] && [ "${#vnames[@]}" -eq "${#files[@]}" ] ||', "true ||"),   # the file-set comparison off; the later lookups default, so the mutant runs instead of crashing
           ('= "${vsums[$k]}" ] || { echo "REFUSE: policy: ${files[$k]}', '= "${vsums[$k]-$(sha256sum <"${files[$k]}" | cut -d\' \' -f1)}" ] || { echo "REFUSE: policy: ${files[$k]}'),
           ('  [ "$C" = "${vsums[$k]}" ] ||', '  [ "$C" = "${vsums[$k]-$C}" ] ||')]
GATE_OFF = ('[ -f "$verdict" ] && [ -s "$verdict" ] ||', "true ||")
RUNNERS = [
 ("runner: files the policy accepted are applied (the fake client is called for every file)", runner_case("clean", r_none, [('[ "$vfirst" = "$mypol  migration_policy.py" ] ||', "false ||")], True, "migrate: 5 applied, 5 total", None)),
 ("runner: a file the policy refuses leaves no verdict: refused, the client is never called", runner_case("refused", r_finding, [GATE_OFF], False, "no verdict at", 0)),
 ("runner: a forged MIGRATE_POLICY_RECEIPT does not help a refused file", runner_case("forged", r_finding, [('[ -f "$verdict" ] && [ -s "$verdict" ] ||', '[ -f "$verdict" ] && [ -s "$verdict" ] || [ -n "${MIGRATE_POLICY_RECEIPT:-}" ] ||')], False, "no verdict at", 0, env_extra={"MIGRATE_POLICY_RECEIPT": "f" * 64})),
 ("runner: a policy self-error (undecodable file) leaves no verdict: refused, the client is never called", runner_case("selferr", r_bad, [GATE_OFF], False, "no verdict at", 0)),
 ("runner: an empty migrations directory is refused, the client is never called", runner_case("emptydir", r_empty, [('[ "${#files[@]}" -gt 0 ] ||', "true ||")], False, "no migrations", 0)),
 ("runner: a missing verdict is refused (fail closed), the client is never called", runner_case("noverdict", lambda d, md, vf: os.unlink(vf), [GATE_OFF], False, "no verdict at", 0)),
 ("runner: an empty verdict is refused, the client is never called", runner_case("emptyverdict", r_empty_verdict, [('[ -s "$verdict" ]', '[ -e "$verdict" ]')], False, "no verdict at", 0)),
 ("runner: an unreadable policy file is refused (never skipped), the client is never called", runner_case("nopolicy", r_no_policy_file, [('[ -n "$mypol" ] ||', "true ||")], False, "is unreadable", 0)),
 ("runner: a verdict written by another policy file is refused", runner_case("otherpolicy", r_other_policy, [('[ "$vfirst" = "$mypol  migration_policy.py" ] ||', "true ||")], False, "was not written by this runner", 0)),
 ("runner: a present file the verdict does not list is refused, the client is never called", runner_case("unlisted", r_unlisted_file, SET_OFF, False, "does not list exactly", 0)),
 ("runner: a verdict entry without a file is refused, the client is never called", runner_case("stale", r_extra_line, SET_OFF, False, "does not list exactly", 0)),
 ("runner: a verdict missing a present file is refused, the client is never called", runner_case("short", r_drop_last_line, SET_OFF, False, "does not list exactly", 0)),
 ("runner: a malformed verdict line is refused, the client is never called", runner_case("malformed", r_malformed, [('{ echo "REFUSE: policy: malformed verdict line" >&2; exit 1; }', "{ vsums+=(0); vnames+=(0); continue; }")], False, "malformed verdict line", 0)),
 ("runner: a file edited after the policy ran is refused BEFORE any session (earlier files untouched)", runner_case("edited", r_edit_last, [('for k in "${!files[@]}"; do\n  [ "$(sha256sum', 'for k in ; do\n  [ "$(sha256sum')], False, "differs from the bytes the policy accepted", 0)),
 ("runner: the runner's own grep refuses a `reset` line even when a verdict lists the file", runner_case("w_reset", forge("SET XACT_ABORT ON;\nreset int;\n"), [("cw='reset|ed|quit|exit'", "cw='ed|quit|exit'")], False, "holds a client directive", 10)),
 ("runner: the runner's own grep is case-insensitive and tolerates a leading tab", runner_case("w_case", forge("SET XACT_ABORT ON;\n\tExit\n"), [(" | tr 'A-Z' 'a-z'", "")], False, "holds a client directive", 10)),
 ("runner: the runner's own grep treats a lone CR as a line end", runner_case("w_cr", forge("SET XACT_ABORT ON;\rquit\n"), [("tr '\\r' '\\n' <\"$body\" | ", "cat \"$body\" | ")], False, "holds a client directive", 10)),
 ("runner: the bytes sent are the verified private copy, not the mounted file rewritten after the copy was made", runner_case("copy", r_none, [('    cat "$body"; printf', '    cat "$f"; printf')], True, "migrate: 5 applied", None, env_extra={"FAKE_REWRITE": "0001_customers.sql:-- REWRITTEN-AFTER-COPY"}, sent_absent="REWRITTEN-AFTER-COPY")),
 ("runner: a file swapped between the up-front check and its send is refused; the swapped bytes are never sent", runner_case("swap", r_none, [('  [ "$C" = "${vsums[$k]}" ] ||', '  [ -n "$C" ] ||')], False, "differs from the bytes the policy accepted", 2, swap="0002_orders.sql:SET XACT_ABORT ON; -- SWAPPED-BYTES", sent_absent="SWAPPED-BYTES")),
]
POLC = RUNNERS + [
 ("policy: a clean directory exits 0 and writes exactly the verdict (policy sha256, then sha256 + name per file), replacing a stale one", pol_case("ok", s_none, [], [("            os.replace(tmp, path)\n", "            pass\n")], 0, "verdict written")),
 ("policy: the verdict is renamed into place, never written in place", pol_case("atomic", s_none, [("            os.replace(tmp, path)\n", "            print('MID', os.path.exists(path)); os.replace(tmp, path)\n")], [("            tmp = write_temp(path, verdict_text(digests, names))\n", "            tmp = path; open(tmp, \"w\", encoding=\"utf-8\").write(verdict_text(digests, names))\n")], 0, "MID False")),
 ("policy: the verdict names the policy file's own bytes", pol_case("me", s_none, [], [('me = hashlib.sha256(fh.read()).hexdigest()', 'me = "0" * 64')], 0, "verdict written")),
 ("policy: the verdict hashes the bytes that were classified", pol_case("bytes", s_none, [], [("digests[f] = hashlib.sha256(raw).hexdigest()", "digests[f] = hashlib.sha256(b\"\").hexdigest()")], 0, "verdict written")),
 ("policy: a stale verdict is removed before classifying, on findings", pol_case("stale", s_finding, [], [("            remove_stale(path)\n            digests = {}", "            digests = {}")], 1, "DROP")),
 ("policy: `reset` at the start of a line is refused (the reviewed exploit file: it clears the client's buffer)", pol_case("w_reset", s_col("reset int NULL,"), [], drop_word("reset"), 1, "command word")),
 ("policy: `Quit` after a tab is refused (mixed case, leading tab)", pol_case("w_quit", s_col("\tQuit int NULL,"), [], drop_word("quit"), 1, "command word")),
 ("policy: `EXIT(` is refused (the client runs the query)", pol_case("w_exit", s_col("  EXIT(SELECT 1) int NULL,"), [], drop_word("exit"), 1, "command word")),
 ("policy: `ed` is refused", pol_case("w_ed", s_col("ed int NULL,"), [], drop_word("ed"), 1, "command word")),
 ("policy: a command word alone on a line inside a string literal is refused (the client matches by line)", pol_case("w_str", s_raw("SET XACT_ABORT ON;\nCREATE VIEW app.v_x AS SELECT 'a\nquit\nb' AS c;\n"), [], drop_word("quit"), 1, "command word")),
 ("policy: a command word alone on a line inside a block comment is refused", pol_case("w_cmt", s_raw("SET XACT_ABORT ON;\n/* note\n  Reset\n*/\nCREATE TABLE app.t_x (id bigint NOT NULL, CONSTRAINT pk_t_x PRIMARY KEY CLUSTERED (id));\n"), [], drop_word("reset"), 1, "command word")),
 ("policy: a lone CR before a command word is a line start", pol_case("w_cr", s_raw("SET XACT_ABORT ON;\rexit\nCREATE TABLE app.t_x (id bigint NOT NULL, CONSTRAINT pk_t_x PRIMARY KEY CLUSTERED (id));\n"), [], drop_word("exit"), 1, "command word")),
 ("policy: a command word as a column name NOT at the line start is accepted", pol_case("w_mid", s_col("  a int, reset int NULL,"), [], [("(?:^|[\\r\\n])[^\\S\\r\\n]*(%s)", "(%s)")], 0, "verdict written")),
 ("policy: an identifier that merely starts with a command word is accepted", pol_case("w_pre", s_col("reset_at datetime2 NULL,"), [], [("(?![A-Za-z0-9_])", "")], 0, "verdict written")),
 ("policy: an empty migrations directory exits 2 (P-SELF), no verdict", pol_case("empty", s_empty, [], [("    if not files: raise SelfError(", "    if False: raise SelfError(")], 2, "P-SELF")),
 ("policy: undecodable bytes exit 2 (P-SELF), no verdict", pol_case("bad", s_bad, [], [("except (OSError, UnicodeDecodeError) as e: raise SelfError", "except (OSError, ZeroDivisionError) as e: raise SelfError")], 2, "cannot read")),
 ("policy: a .sql that is a directory exits 2 (P-SELF), no verdict", pol_case("dir", s_dir, [], [("except (OSError, UnicodeDecodeError) as e: raise SelfError", "except (UnicodeDecodeError, ZeroDivisionError) as e: raise SelfError")], 2, "cannot read")),
 ("policy: findings exit 1, not the self-error code, no verdict", pol_case("find", s_finding, [], [("                return 1\n            tmp", "                return 2\n            tmp")], 1, "DROP")),
 ("policy: an exception while classifying one file is a named finding (P-INTERNAL), exit 1", pol_case("int", s_none, FAULT_MIG, EXC_MIG, 1, "P-INTERNAL")),
 ("policy: an exception outside classification exits 2 with a named message and leaves no verdict", pol_case("main", s_none, FAULT_RECEIPT, EXC_MAIN, 2, "P-SELF: internal error")),
 ("caller: sqlserver-live.sh stops when the policy service exits 1 on every policy line", live_case(1)),
 ("caller: sqlserver-live.sh stops when the policy service exits 2 on every policy line", live_case(2)),
]
CTRL_NAME, META_NAME = "control: the unmutated module is green", "selftest-count: the count hook equals this run, every case reported once"
REG = []
for name, rule, mut, frag, mfonly in RED:
    if mfonly and not MF: continue
    REG.append(("%s %s" % (rule, name), "red", name, rule, mut, frag))
REG += [(name, "green", name, "", mut, "") for name, mut in OKS]
REG.append((CTRL_NAME, "control", CTRL_NAME, "", None, ""))
REG.append(("%s" % "foreign root scripts with offending shapes do not turn the unit red", "assembled", "foreign root scripts with offending shapes do not turn the unit red", "", foreign_mut, ""))
REG.append(("%s" % "repo.yaml in block style with reordered keys is read properly", "assembled", "repo.yaml in block style with reordered keys is read properly", "", repoyaml_mut, ""))
for pname, prun in POLC: REG.append((pname, "pol", pname, "", prun, ""))
REG.append((META_NAME, "meta", META_NAME, "", None, ""))
if CNT: print("would run: %d ok" % len(REG)); sys.exit(0)   # before any copy: nothing executes
if ONLY: sel = [e for e in REG if (e[1] == "red" and e[3] == ONLY) or e[1] == "control"]   # the neuter script's rule filter
else: sel = list(REG)
if SEL: sel = [e for e in sel if re.search(SEL, e[0])]
if SEL and not sel: print("sqlserver-selftest: SELFTEST_ONLY=%r matched no case" % SEL); sys.exit(1)
ctrl = os.path.join(T, "pristine"); shutil.copytree(MOD, ctrl, symlinks=True)
lines, meta = [], []
# Every copy + mutation + digest check is independent (own directory, own mutator): they run in a bounded thread pool (file I/O releases the GIL) and are
# consumed IN REGISTRY ORDER, so `lines`, `meta` and the first "mutation did not change the tree" failure are exactly what the serial loop produced.
from concurrent.futures import ThreadPoolExecutor
def prep_one(job):
    i, (label, kind, name, rule, mut, frag), pre = job
    d = os.path.join(T, "%s%03d" % (pre, i)); shutil.copytree(ctrl, d, symlinks=True); before = digest(d)
    if mut:
        mut(d)
        if digest(d) == before: return "FAIL [%s] %s: mutation did not change the tree" % (rule, name)
    return None
jobs = [(i, e, "c") for i, e in enumerate(e for e in sel if e[1] not in ("meta", "assembled", "pol"))] + [(i, e, "a") for i, e in enumerate(e for e in sel if e[1] == "assembled")]
with ThreadPoolExecutor(max_workers=8) as pool: prep_res = list(pool.map(prep_one, jobs))
for (i, (label, kind, name, rule, mut, frag), pre), err in zip(jobs, prep_res):
    if err: print(err); sys.exit(1)
    d = os.path.join(T, "%s%03d" % (pre, i))
    if pre == "c":
        lines.append("%s\t%d\t" % (d, 1 if MF else 0)); meta.append((kind, name, rule, frag, d))
    else:
        lines.append("%s\t0\t" % d); meta.append(("green", name, rule, frag, d))
# The batch is split into NB chunks checked by NB concurrent processes: one process held every copy and, on a loaded hosted
# runner, passed its 120 s hang guard (seen twice on master). Results are keyed by copy directory ("### <dir> <rc>"), so the
# split cannot change a verdict; every chunk keeps the 120 s guard, and a copy that no chunk reports still fails below.
NB = max(1, min(4, int(os.environ.get("SQLSERVER_SELFTEST_BATCHES", "4") or 4)))
chunks = [lines[k::NB] for k in range(NB)]
procs = []
for k, ch in enumerate(chunks):
    if not ch: continue
    bf = os.path.join(T, "batch%d.txt" % k); open(bf, "w").write("\n".join(ch) + "\n")
    procs.append(subprocess.Popen(["bash", CHECK, "--batch", bf], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True))
# the policy / runner cases are independent of the batch (their own temp dirs): they run in the pool WHILE the check processes work; their verdicts are
# printed afterwards in registry order, as before
pol_sel = [e for e in sel if e[1] == "pol"]
def pol_one(e):
    a_ = e[4](False); b_ = e[4](True)
    return a_, b_
polpool = ThreadPoolExecutor(max_workers=4); pol_futs = [polpool.submit(pol_one, e) for e in pol_sel]
outs = []
for pr in procs:
    o, _e = pr.communicate(timeout=120)
    outs.append(o)
pol_res = [f.result() for f in pol_futs]; polpool.shutdown()
res, cur = {}, None
for ln in "\n".join(outs).split("\n"):
    if ln.startswith("### "): p = ln.split(); cur = p[1]; res[cur] = [int(p[2]), []]
    elif cur is not None: res[cur][1].append(ln)
ok = bad = 0
for kind, name, rule, frag, d in meta:
    rc, out = res.get(d, [None, []]); text = "\n".join(out)
    if kind in ("control", "green"):
        if rc == 0 and "FAIL 0" in text: ok += 1
        else: print("FAIL [GREEN] %s: rc=%s %s" % (name, rc, text.strip()[:300])); bad += 1
    else:
        want = "FAIL %s:" % rule
        if rc == 1 and want in text and (frag in text if frag else True): ok += 1
        else: print("FAIL [%s] %s: rc=%s, wanted %r containing %r; got %s" % (rule, name, rc, want, frag, text.strip()[:300])); bad += 1
npol = 0
for (label, kind, name, rule, prun, frag), (pa_, pb_) in zip(pol_sel, pol_res):
    npol += 1
    if pa_ and not pb_: ok += 1
    else: print("FAIL [POLICY] %s: right behaviour %s, mutant still right %s" % (name, pa_, pb_)); bad += 1
# the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as the registry holds, and every selected case must have
# reported exactly once (a case that reaches the batch without the registry, or is registered and never reported, turns this red)
if any(e[1] == "meta" for e in sel):
    h = subprocess.run(["bash", SELF], capture_output=True, text=True, timeout=60, env=dict(os.environ, SELFTEST_COUNT_ONLY="1"))
    m = re.search(r"^would run: ([0-9]+) ok$", h.stdout, re.M)
    nsel = sum(1 for e in sel if e[1] != "meta")
    if m and int(m.group(1)) == len(REG) and ok + bad == nsel == len(meta) + npol: ok += 1
    else: print("FAIL [COUNT] %s: hook says %r, the registry holds %d; selected %d, batch ran %d, reported %d" % (META_NAME, m and m.group(1), len(REG), nsel, len(meta), ok + bad)); bad += 1
if SEL: print("sqlserver-selftest: filtered run: %d of %d selected, %d passed, %d failed" % (len(sel), len(REG), ok, bad))   # distinct from "N ok": never a suite count
else: print("%d ok, %d failed" % (ok, bad))
sys.exit(1 if bad else 0)
PY
rc=$?
# END-OF-RUN ASSERTION: the trap that removes the temp dir only fires if this shell is still alive when the suite ends (an `exec` of the
# interpreter used to replace the shell and leaked one directory per run, two with the hook-check re-run). Remove it here and fail loudly if it is still there.
rm -rf "$T"; trap - EXIT
if [ -e "$T" ]; then echo "FAIL [TMP] the suite's temp dir $T was not removed" >&2; rc=1; fi
exit "$rc"
