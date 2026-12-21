#!/usr/bin/env bash
# oracle-selftest.sh - hermetic: drives scripts/oracle-check.sh over scratch copies of the real module, one or more mutations per rule. Each mutation is asserted
# APPLIED EXACTLY ONCE (the anchor occurs once, the tree differs afterwards) and must turn its rule RED with its message; the unmutated control and every
# honest variant (a new table, a new index, a destructive migration WITH its ack, an annotated Free-only line...) must stay GREEN. One python process checks
# every copy (--batch). bash, python3 and coreutils only; no docker, no network. Prints `N ok, M failed`; exit 1 on any failure.
#   SELFTEST_ONLY=<regex>   runs only the cases whose label matches and FAILS when it matches none; its last line is `filtered run: S of N selected, X passed, Y failed`
#   SELFTEST_COUNT_ONLY=1   prints `would run: N ok` (N = every case a full run reports; no case executes) and exits 0. Every case is one entry of ONE
#                           registry (REG); the last case runs the hook and compares it with this run's own count.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
CHECK=${ORACLE_CHECK:-$MOD/scripts/oracle-check.sh}
if [ -f "$MOD/module.json" ]; then MF=(--manifest); MFN=1; echo "manifest cases: run"; else MF=(); MFN=0; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ "${SELFTEST_ANNOUNCE_ONLY:-}" = 1 ] && exit 0
T=$(mktemp -d "${TMPDIR:-/tmp}/oracle-selftest.XXXXXX"); trap 'rm -rf "$T"' EXIT
# the control: the check on the module as shipped, with the same flag the batch rows below carry, must be green before any mutation is judged
if [ -z "${SELFTEST_COUNT_ONLY:-}" ]; then
  bash "$CHECK" ${MF[@]+"${MF[@]}"} --root "$MOD" >"$T/control.txt" 2>&1 || { echo "FAIL control: the check on the module itself is red"; tail -n 6 "$T/control.txt"; exit 1; }
fi
exec python3 -I -B - "$MOD" "$CHECK" "$T" "$MFN" "$HERE/$(basename "${BASH_SOURCE[0]}")" <<'PY'
import hashlib, os, re, shutil, subprocess, sys
MOD, CHECK, T, MF, SELF = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1", sys.argv[5]
CNT, SEL = os.environ.get("SELFTEST_COUNT_ONLY"), os.environ.get("SELFTEST_ONLY")
O = "oracle/"
def digest(root):
    h = hashlib.sha256()
    for dp, dn, fn in sorted(os.walk(root)):
        dn.sort()
        for f in sorted(fn):
            p = os.path.join(dp, f); h.update(("%s %o %s\n" % (p[len(root):], os.lstat(p).st_mode, hashlib.sha256(open(p, "rb").read()).hexdigest())).encode())
    return h.hexdigest()
def sub(rel, old, new, all_=False):
    def f(root):
        p = os.path.join(root, rel); s = open(p).read()
        n = s.count(old)
        if n == 0: raise SystemExit("mutation anchor not found in %s: %r" % (rel, old))
        if n > 1 and not all_: raise SystemExit("mutation anchor is not unique in %s (%d): %r" % (rel, n, old))
        open(p, "w").write(s.replace(old, new))
    return f
def rsub(rel, pat, new, flags=re.S):
    def f(root):
        p = os.path.join(root, rel); s = open(p).read(); t, n = re.subn(pat, new, s, count=0, flags=flags)
        if n != 1: raise SystemExit("regex mutation matched %d times in %s: %r" % (n, rel, pat))
        open(p, "w").write(t)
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
def many(*fs):
    def f(root):
        for g in fs: g(root)
    return f
CO, OB, RR, RT, MT = O + "compose.yml", O + "compose.observability.yml", O + "observability/alerts/oracle.rules.yml", O + "observability/alerts/oracle.rules.test.yml", O + "observability/metrics.toml"
RO, HD, MG, LG = O + "bootstrap/10-roles.sql", O + "bootstrap/20-hardening.sql", O + "bootstrap/migrate.sh", O + "bootstrap/ledger.sql"
M1, RB, RM, LV = O + "migrations/0001_customers.sql", O + "observability/RUNBOOK.md", O + "README.md", "scripts/oracle-live.sh"
def mig(n, body): return write(O + "migrations/%04d_x_%d.sql" % (n, n), body)
# (label, rule, mutation, message fragment, manifest-only)
RED = [
 ("HOST before a CREATE", "MIGRATION", mig(6, "HOST touch /tmp/m\nCREATE TABLE IF NOT EXISTS t6 (a NUMBER(1));\n"), "starts with 'HOST'", False),
 ("CONNECT / AS SYSDBA in a migration", "MIGRATION", mig(6, "CONNECT / AS SYSDBA\nCREATE TABLE IF NOT EXISTS t6 (a NUMBER(1));\n"), "starts with 'CONNECT'", False),
 ("a bang command", "MIGRATION", mig(6, "!id\nCREATE TABLE IF NOT EXISTS t6 (a NUMBER(1));\n"), "not a client command", False),
 ("HOST after a blank line", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (a NUMBER(1))\n\nHOST id\n;\n"), "blank inside the statement", False),
 ("a dash literal hides a GRANT", "MIGRATION", mig(6, "SELECT '--' FROM dual; GRANT SELECT ON customers TO PUBLIC\n;\n"), "exactly one statement", False),
 ("INMEMORY after a dash literal", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (c VARCHAR2(5 CHAR) DEFAULT '--') INMEMORY\n;\n"), "INMEMORY", False),
 ("INMEMORY after a q-quoted literal", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (c VARCHAR2(40 CHAR) DEFAULT q'[--;]') INMEMORY;\n"), "INMEMORY", False),
 ("PARTITION BY after a block comment", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (a NUMBER(1)) /* x */ PARTITION BY HASH (a) PARTITIONS 2;\n"), "PARTITION BY", False),
 ("a hint naming a refused feature", "MIGRATION", mig(6, "INSERT /*+ PARALLEL(4) */ INTO t SELECT 1 FROM dual;\n"), "PARALLEL(", False),
 ("a dash literal then a refused name in a query", "FORBIDDEN-FEATURE", write(O + "queries/q2.sql", "SELECT '--' FROM dual INMEMORY;\n"), "INMEMORY", False),
 ("free-only does not excuse a name that is NOT in Free (sql)", "FORBIDDEN-FEATURE", write(O + "queries/q2.sql", "SELECT 1 FROM dual; -- DATA GUARD free-only: x\n"), "DATA GUARD", False),
 ("free-only does not excuse a name that is NOT in Free (doc)", "FORBIDDEN-FEATURE", append(RB, "use DGMGRL here free-only: because"), "DGMGRL", False),
 ("the DIRTY message lost the running-statement warning", "MIGRATION", sub(MG, "FROM v\\$session WHERE username = 'APP_MIGRATOR'", "FROM v\\$sessionx"), "APP_MIGRATOR'", False),
 ("PDBADMIN no longer locked", "ACL-CHECK", sub(HD, "ALTER USER pdbadmin ACCOUNT LOCK;", "-- nothing"), "ALTER USER pdbadmin ACCOUNT LOCK", False),
 ("SYSTEM no longer locked in the root", "ACL-CHECK", sub(O + "bootstrap/init.sh", "ALTER USER system ACCOUNT LOCK CONTAINER=ALL", "ALTER USER system IDENTIFIED"), "does not lock SYSTEM", False),
 ("acl-check lost the root account audit", "ACL-CHECK", sub(O + "bootstrap/acl-check.sh", "ROOT-DONE", "R-DONE", True), "CDB-root account audit", False),
 ("acl-check lost the OPEN-account allow list", "ACL-CHECK", sub(O + "bootstrap/acl-check.sql", "u.username NOT IN ('SYS','APP_MIGRATOR','APP_LEDGER','APP_RW','APP_RO','ORA_MONITOR')", "u.username NOT IN ('SYS')"), "OPEN-account allow list", False),
 ("the monitor is granted the base audit trail", "ACL-CHECK", sub(RO, "GRANT SELECT ON sys.v_$log_history TO ora_monitor;", "GRANT SELECT ON sys.v_$log_history TO ora_monitor;\nGRANT SELECT ON audsys.unified_audit_trail TO ora_monitor;"), "grants the audit trail", False),
 ("the PUBLIC re-check is gone", "ACL-CHECK", sub(HD, "-20010", "-20099"), "-20010", False),
 ("metrics read the base audit trail", "METRICS", sub(MT, "from app_obs.failed_logons_5m", "from audsys.unified_audit_trail"), "base audit trail", False),
 ("metrics use the deprecated seconds_in_wait", "METRICS", sub(MT, "wait_time_micro / 1000000", "seconds_in_wait"), "seconds_in_wait", False),
 ("a new alert lost its quiet case", "ALERT-TEST", rsub(RT, r'  - interval: 1m\n    input_series:\n      - series: .oracledb_redo_switches_1h\{instance="a"\}.\n        values: .5x12.\n    alert_rule_test:\n      - eval_time: 10m\n        alertname: OracleRedoSwitchRateHigh\n        exp_alerts: \[\]\n', ""), "OracleRedoSwitchRateHigh has no quiet case", False),
 ("the export lost its flashback time", "ROLE", sub(O + "bootstrap/backup.sh", '"flashback_scn=$scn"', '"parallel=1"'), "flashback_scn=$scn", False),
 ("the restore logs in with the SYS password", "ROLE", sub(O + "bootstrap/backup.sh", 'userid="/ as sysdba"', 'userid=sys/x'), "OS-authenticated restore", False),
 ("the drill stopped using the module's own export", "ROLE", sub(O + "bootstrap/backup.sh", "exp=$(do_export)", "exp=$(echo x)"), "module's own export", False),
 ("the bootstrap exports passwords in the environment", "SECRETS", sub(O + "bootstrap/init.sh", "export ORA_DEFINES_FILE=$DF", "export ORA_DEFINES=$DF"), "environment variable", False),
 ("ARCHIVELOG switched on", "HARDENING", sub(CO, 'ENABLE_ARCHIVELOG: "false"', 'ENABLE_ARCHIVELOG: "true"'), "turns ARCHIVELOG on", False),
 ("a #prefix line inside an open statement", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (\n#CONNECT / AS SYSDBA\n a NUMBER(1));\n"), "starts with '#'", False),
 ("a #prefix line inside a multi-line string literal", "MIGRATION", mig(6, "INSERT INTO customers (email, name) VALUES ('a@x.test', 'a\n#connect / as sysdba\nb');\n"), "starts with '#'", False),
 ("a #prefix line inside a block comment", "MIGRATION", mig(6, "/* a\n#connect\n*/ CREATE TABLE IF NOT EXISTS t6 (a NUMBER(1));\n"), "starts with '#'", False),
 ("a line that is only a dot", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (\n.\n a NUMBER(1));\n"), "starts with '.'", False),
 ("a line that is only a slash", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (\n/\n a NUMBER(1));\n"), "starts with `/`", False),
 ("a line starting with $", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (\n$id\n a NUMBER(1));\n"), "starts with '$'", False),
 ("a line starting with ~ (the moved prefix)", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (\n~x\n a NUMBER(1));\n"), "starts with '~'", False),
 ("a line starting with @", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (\n@x\n a NUMBER(1));\n"), "starts with '@'", False),
 ("the migrate service runs as the oracle user", "MIGRATION", sub(CO, 'user: "1000:1000"', 'user: "54321:54321"'), "non-oracle OS user", False),
 ("the migrate service holds the SYS secret", "MIGRATION", sub(CO, "      - oracle_migrator_password\n      - oracle_ledger_password\nvolumes:", "      - oracle_migrator_password\n      - oracle_sys_password\nvolumes:"), "must not hold the SYS secret", False),
 ("init.sh runs the migrations in the server container", "MIGRATION", sub(O + "bootstrap/init.sh", "# the MIGRATIONS do not run here", "bash /bootstrap/migrate.sh\n# the MIGRATIONS do not run here"), "inside the server container", False),
 ("the exporter lost its connection lifetime", "METRICS", sub(O + "bootstrap/exporter-config.sh", "connMaxLifetime: 1m", "maxIdleConns: 2"), "connMaxLifetime", False),
 ("service accounts expire again", "ROLE", sub(RO, "PASSWORD_LIFE_TIME UNLIMITED PASSWORD_GRACE_TIME", "PASSWORD_LIFE_TIME 365 PASSWORD_GRACE_TIME"), "PASSWORD_LIFE_TIME UNLIMITED", False),
 ("the defines file is back on the disk layer", "SECRETS", sub(O + "bootstrap/init.sh", 'RUNDIR=${ORA_RUNDIR:-/run/ora}', 'RUNDIR=${ORA_RUNDIR:-/tmp}'), "/run/ora tmpfs", False),
 ("the view owner is not an audited account", "ACL-CHECK", sub(O + "bootstrap/acl-check.sql", "SELECT 'APP_OBS',      '', ''                           FROM dual", "SELECT 'APP_META_X', '', '' FROM dual"), "APP_OBS", False),
 ("the Oracle components lost their direct grants", "ACL-CHECK", sub(HD, "UTL_RECOMP.RECOMP_SERIAL", "UTL_RECOMP.NOTHING"), "UTL_RECOMP", False),
 ("a new account alert lost its quiet case", "ALERT-TEST", rsub(RT, r'  - interval: 1m\n    input_series:\n      - series: .oracledb_accounts_not_open\{instance="a"\}.\n        values: .0x12.\n    alert_rule_test:\n      - eval_time: 10m\n        alertname: OracleAccountNotOpen\n        exp_alerts: \[\]\n', ""), "OracleAccountNotOpen has no quiet case", False),
 ("a line comment ending in ; hides a client command", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (n NUMBER(1)) -- x;\nCONNE / AS SYSDBA\nCREATE TABLE IF NOT EXISTS t7 (n NUMBER(1));\n"), "ends with `;` inside a comment", False),
 ("a block comment ending in ; ends the statement for SQL*Plus", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (n NUMBER(1)) /* x;\n*/;\n"), "ends with `;` inside a comment", False),
 ("a string literal ending in ; ends the statement for SQL*Plus", "MIGRATION", mig(6, "INSERT INTO customers (email, name) VALUES ('a;\nb', 'c');\n"), "ends with `;` inside a comment", False),
 ("a trailing comment holding the terminator", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (n NUMBER(1)) -- ;\n;\n"), "ends with `;` inside a comment", False),
 ("the HELP shortcut ?", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (\n? set\n n NUMBER(1));\n"), "starts with '?'", False),
 ("the terminator rule is gone", "MIGRATION", sub(O + "bootstrap/oracle_sql.py", '        if t.endswith(";"):', '        if False and t.endswith(";"):'), "does not refuse a line that ends with `;` inside", False),
 ("Makefile missing", "CLOSED-WORLD", delete(O + "Makefile"), "oracle/Makefile is missing", False),
 ("check-fast no longer runs the check", "MAKEFILE", sub(O + "Makefile", "\tbash $(SCRIPTS)/oracle-check.sh", "\ttrue"), "check-fast must run", False),
 ("check-fast also runs the live lane", "MAKEFILE", sub(O + "Makefile", "\tbash $(SCRIPTS)/oracle-check.sh", "\tbash $(SCRIPTS)/oracle-check.sh\n\tbash $(SCRIPTS)/oracle-live.sh"), "must not depend on or run the live lane", False),
 ("verify depends on the live lane", "MAKEFILE", sub(O + "Makefile", "verify: check-fast rules-test", "verify: check-fast rules-test test"), "must not depend on or run the live lane", False),
 ("verify lost the selftest", "MAKEFILE", sub(O + "Makefile", "\tbash $(SCRIPTS)/tests/oracle-selftest.sh", "\ttrue"), "verify must depend on check-fast and run the selftest", False),
 ("test no longer runs the live lane", "MAKEFILE", sub(O + "Makefile", "\tbash $(SCRIPTS)/oracle-live.sh", "\ttrue"), "test must run", False),
 ("the never-in-CI comment is gone", "MAKEFILE", sub(O + "Makefile", "NEVER in CI", "sometimes in CI"), "NEVER in CI", False),
 ("SCRIPTS is no longer overridable", "MAKEFILE", sub(O + "Makefile", "SCRIPTS ?= ../scripts", "SCRIPTS = ../scripts"), "SCRIPTS ?=", False),
 ("repo.yaml names another language", "REPO-YAML", write("repo.yaml", 'units:\n  - { id: "oracle", kind: "database", language: "zz", path: "oracle" }\n'), "repo.yaml has no unit", False),
 ("repo.yaml names another path", "REPO-YAML", write("repo.yaml", 'units:\n  - { id: "oracle", kind: "database", language: "oracle", path: "zz" }\n'), "repo.yaml has no unit", False),
 ("repo.yaml lacks the unit", "REPO-YAML", write("repo.yaml", 'units:\n  - { id: "other", kind: "database", language: "mysql", path: "other" }\n'), "repo.yaml has no unit", False),
 ("manifest names another unit", "MODULE-JSON", sub("module.json", '"unit_kind": "database"', '"unit_kind": "service"'), "module.json must be exactly", True),
 ("a script that no rule scans", "MODULE-JSON", write("scripts/extra.sh", "echo hi\n"), "not on MODULE_SCRIPTS", True),
 ("required file missing", "CLOSED-WORLD", delete(O + "observability/external-metrics.txt"), "observability/external-metrics.txt is missing", False),
 ("unlisted file", "CLOSED-WORLD", write(O + "notes.txt", "x\n"), "oracle/notes.txt is not a known file", False),
 ("compose digest differs from the lock", "IMAGE-PIN", sub(CO, "sha256:f5a1791bf562", "sha256:aaaaaaaaaaaa", True), "both on the image of image.lock", False),
 ("lock tag latest", "IMAGE-PIN", sub(O + "image.lock", "oracle.tag = 23.26.4.0", "oracle.tag = latest"), "non-latest tag", False),
 ("lite variant", "IMAGE-PIN", sub(O + "image.lock", "oracle.tag = 23.26.4.0", "oracle.tag = 23.26.4.0-lite"), "-lite variant", False),
 ("a repackaged image", "IMAGE-PIN", sub(O + "image.lock", "oracle.image = container-registry.oracle.com/database/free", "oracle.image = docker.io/example/oracle-free"), "vendor's", False),
 ("exporter digest differs", "IMAGE-PIN", sub(OB, "sha256:3cfbbffd3874", "sha256:bbbbbbbbbbbb"), "must equal observability/image.lock", False),
 ("lock too old", "STALE", sub(O + "image.lock", "verified_utc = 2026-12-08", "verified_utc = 2019-01-01"), "over 365 days", False),
 ("password literal", "SECRETS", append(O + "bootstrap/grants.sql", "-- password = \"Sup3rSecret1\""), "password literal", False),
 ("password in compose env", "SECRETS", sub(CO, "ORACLE_CHARACTERSET: AL32UTF8", "ORACLE_PWD: abc"), "password in the environment", False),
 ("user/password on a command line", "SECRETS", append(O + "bootstrap/sql.sh", "sqlplus scott/tiger@//localhost/FREEPDB1 @x"), "user/password on a command line", False),
 ("expdp without parfile", "SECRETS", append(O + "bootstrap/sql.sh", "expdp userid=u schemas=x"), "without a parfile", False),
 ("secret reader lost its charset", "SECRETS", sub(O + "bootstrap/lib.sh", "{12,128}", "{1,128}"), "charset/length rule", False),
 ("cap_drop removed", "HARDENING", sub(CO, "cap_drop: [ALL]", "cap_drop: []", True), "lacks cap_drop ALL", False),
 ("privileged", "HARDENING", sub(CO, "    cpus: 2\n", "    cpus: 2\n    privileged: true\n"), "privileged", False),
 ("pids over 2048", "HARDENING", sub(CO, "pids_limit: 2048", "pids_limit: 4096"), "pids_limit <= 2048", False),
 ("docker socket", "HARDENING", sub(CO, "      - ./conf:/conf:ro", "      - /var/run/docker.sock:/s"), "docker", False),
 ("published port", "NO-PORTS", sub(CO, "    cpus: 2\n", "    cpus: 2\n    ports: [\"127.0.0.1:1521:1521\"]\n"), "publishes a port", False),
 ("AWR package in a migration", "FORBIDDEN-FEATURE", mig(6, "CREATE TABLE IF NOT EXISTS t6 (a NUMBER(1)); -- DBMS_WORKLOAD_REPOSITORY\n"), "DBMS_WORKLOAD_REPOSITORY", False),
 ("DBA_HIST view in a query", "FORBIDDEN-FEATURE", write(O + "queries/q2.sql", "SELECT * FROM dba_hist_sqlstat;\n"), "DBA_HIST_", False),
 ("ASH view in the runbook", "FORBIDDEN-FEATURE", append(RB, "`SELECT * FROM v$active_session_history;`"), "ACTIVE_SESSION_HISTORY", False),
 ("SQL Tuning in metrics", "FORBIDDEN-FEATURE", append(MT, "# DBMS_SQLTUNE"), "DBMS_SQLTUNE", False),
 ("Partitioning in a migration", "FORBIDDEN-FEATURE", mig(6, "CREATE TABLE IF NOT EXISTS t6 (a NUMBER(1)) PARTITION BY HASH (a) PARTITIONS 2;\n"), "PARTITION BY", False),
 ("Data Guard in a script", "FORBIDDEN-FEATURE", append(O + "bootstrap/sql.sh", "# dgmgrl switchover"), "DGMGRL", False),
 ("parallel in a query", "FORBIDDEN-FEATURE", write(O + "queries/q2.sql", "SELECT /*+ PARALLEL(4) */ 1 FROM dual;\n"), "PARALLEL", False),
 ("README refusal list lost a name", "FORBIDDEN-FEATURE", sub(RM, "DBMS_SQLTUNE", "DBMS_SQL_TUNE_X", True), "README.md's refusal list lacks DBMS_SQLTUNE", False),
 ("runner stopped using the shared SQL reader", "FORBIDDEN-FEATURE", sub(MG, "oracle_sql.py statements", "oracle_sql.py nothing"), "does not run the shared reader", False),
 ("the runner hands the migration to SQL*Plus again", "MIGRATION", sub(MG, '"${frames[$v]}" | execute 2>&1', '"${frames[$v]}" | ora app_migrator "$S/oracle_migrator_password" 2>&1'), "lost", False),
 ("the runner keeps the line rules on the executed path", "MIGRATION", sub(MG, 'statements "$f" --no-lint', 'statements "$f"'), "lost", False),
 ("the old restricted SQL*Plus path is back in lib.sh", "MIGRATION", sub(O + "bootstrap/lib.sh", "# ora_sys:", "ora_r() { sqlplus -S -L -R 3 /nolog; }\n# ora_sys:"), "SQL*Plus migration path", False),
 ("the executor lets the driver rewrite escapes", "MIGRATION", sub(O + "bootstrap/Exec.java", "s.setEscapeProcessing(false);", "", True), "setEscapeProcessing", False),
 ("the executor batches raw text", "MIGRATION", sub(O + "bootstrap/Exec.java", "s.execute(sql);", "s.addBatch(sql); s.executeBatch();"), "executeBatch", False),
 ("the executor stopped verifying the count", "MIGRATION", sub(O + "bootstrap/Exec.java", 'return bad("more input than COUNT " + n);', 'System.err.print("");'), "more input than COUNT", False),
 ("the executor takes the credential from the environment", "MIGRATION", sub(O + "bootstrap/Exec.java", "new String(Files.readAllBytes(Paths.get(a[2])), StandardCharsets.UTF_8)", "System.getenv(\"PW\")"), "getenv", False),
 ("the executor lost its statement timeout", "MIGRATION", sub(O + "bootstrap/Exec.java", "s.setQueryTimeout(stmtTimeout);", ""), "setQueryTimeout", False),
 ("the executor stopped requiring encryption", "MIGRATION", sub(O + "bootstrap/Exec.java", 'p.setProperty("oracle.net.encryption_client", "REQUIRED");', ""), "oracle.net.encryption_client", False),
 ("the executor accepts any encryption type", "MIGRATION", sub(O + "bootstrap/Exec.java", 'p.setProperty("oracle.net.encryption_types_client", "( AES256 )");', ""), "encryption_types_client", False),
 ("the executor stopped requiring the checksum", "MIGRATION", sub(O + "bootstrap/Exec.java", 'p.setProperty("oracle.net.crypto_checksum_client", "REQUIRED");', ""), "crypto_checksum_client", False),
 ("the executor accepts any checksum type", "MIGRATION", sub(O + "bootstrap/Exec.java", 'p.setProperty("oracle.net.crypto_checksum_types_client", "( SHA256 )");', ""), "crypto_checksum_types_client", False),
 ("a connection failure exits 1 again", "MIGRATION", sub(O + "bootstrap/Exec.java", "            return 3;", "            return 1;"), "must exit 3", False),
 ("the secret file's trailing newline is refused again", "MIGRATION", sub(O + "bootstrap/Exec.java", 'if (pw.endsWith("\\r\\n"))', 'if (false)'), "endsWith", False),
 ("an empty secret file is no longer named", "MIGRATION", sub(O + "bootstrap/Exec.java", 'return bad("secret file is empty");', 'return bad("secret file");'), "secret file is empty", False),
 ("a multi-line secret file is no longer named", "MIGRATION", sub(O + "bootstrap/Exec.java", 'return bad("secret file holds more than one line");', 'return bad("secret file");'), "more than one line", False),
 ("an exception before the connect exits 1 again", "MIGRATION", sub(O + "bootstrap/Exec.java", "rc = phase;", "rc = 1;"), "rc = phase", False),
 ("the connect phase is no longer marked", "MIGRATION", sub(O + "bootstrap/Exec.java", "        phase = 3;\n", ""), "phase = 3", False),
 ("the statement-loop phase is no longer marked", "MIGRATION", sub(O + "bootstrap/Exec.java", "        phase = 1;\n", ""), "phase = 1", False),
 ("Throwable is no longer caught in main", "MIGRATION", sub(O + "bootstrap/Exec.java", "catch (Throwable t)", "catch (Exception t)"), "catch (Throwable", False),
 ("the runner keeps the started row when nothing ran", "MIGRATION", sub(MG, '[ "$rc" -eq 2 ] || [ "$rc" -eq 3 ]', '[ "$rc" -eq 98 ]'), "lost", False),
 ("the executor file is gone", "CLOSED-WORLD", delete(O + "bootstrap/Exec.java"), "Exec.java", False),
 ("unterminated string", "SQL-SYNTAX", mig(6, "CREATE TABLE IF NOT EXISTS t6 (a VARCHAR2(5 CHAR) DEFAULT 'x);\n"), "unterminated string", False),
 ("unbalanced parenthesis", "SQL-SYNTAX", mig(6, "CREATE TABLE IF NOT EXISTS t6 (a NUMBER(1);\n"), "unbalanced (", False),
 ("missing terminator", "SQL-SYNTAX", write(O + "queries/q2.sql", "SELECT 1 FROM dual\n"), "no terminating ;", False),
 ("migration gap", "MIGRATION", mig(7, "CREATE TABLE IF NOT EXISTS t7 (a NUMBER(1));\n"), "contiguous", False),
 ("two statements in a file", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (a NUMBER(1));\nCREATE TABLE IF NOT EXISTS t7 (a NUMBER(1));\n"), "exactly one statement", False),
 ("CREATE without IF NOT EXISTS", "MIGRATION", mig(6, "CREATE TABLE t6 (a NUMBER(1));\n"), "without IF NOT EXISTS", False),
 ("GRANT in a migration", "MIGRATION", mig(6, "GRANT SELECT ON customers TO app_ro_role;\n"), "forbidden statement or word", False),
 ("DROP without ack", "MIGRATION", mig(6, "DROP TABLE IF EXISTS customers;\n"), "destructive statement without", False),
 ("shrinking MODIFY without ack", "MIGRATION", mig(6, "ALTER TABLE customers MODIFY (name VARCHAR2(10 CHAR));\n"), "destructive statement without", False),
 ("float money", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (a BINARY_DOUBLE);\n"), "floating-point", False),
 ("VARCHAR2 without semantics", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (a VARCHAR2(10));\n"), "without CHAR/BYTE", False),
 ("DATE column", "MIGRATION", mig(6, "CREATE TABLE IF NOT EXISTS t6 (a DATE);\n"), "uses DATE", False),
 ("runner lost its lock", "MIGRATION", sub(MG, "FOR UPDATE WAIT %s", "FOR SHARE WAIT %s"), "lost 'FOR UPDATE WAIT %s'", False),
 ("runner lost the dirty refusal", "MIGRATION", sub(MG, "DIRTY:", "OOPS:"), "lost 'die \"DIRTY:'", False),
 ("DBA granted", "ROLE", sub(RO, "GRANT CREATE SESSION TO app_ro;", "GRANT DBA TO app_ro;"), "grants DBA", False),
 ("ANY privilege", "ROLE", sub(RO, "GRANT CREATE SESSION, CREATE TABLE, CREATE SEQUENCE, CREATE VIEW TO app_migrator;", "GRANT CREATE SESSION, CREATE ANY TABLE TO app_migrator;"), "ANY privilege", False),
 ("unlimited tablespace", "ROLE", sub(RO, "GRANT CREATE SESSION TO app_ledger;", "GRANT CREATE SESSION, UNLIMITED TABLESPACE TO app_ledger;"), "UNLIMITED TABLESPACE", False),
 ("admin option", "ROLE", sub(RO, "GRANT app_rw_role TO app_rw;", "GRANT app_rw_role TO app_rw WITH ADMIN OPTION;"), "ADMIN/GRANT OPTION", False),
 ("account without profile", "ROLE", sub(RO, 'QUOTA 3G ON app_data PROFILE app_profile;', 'QUOTA 3G ON app_data;'), "no PROFILE APP_PROFILE", False),
 ("quota removed", "ROLE", sub(RO, 'TEMPORARY TABLESPACE temp QUOTA 3G ON app_data PROFILE app_profile;', 'TEMPORARY TABLESPACE temp PROFILE app_profile;'), "no explicit QUOTA", False),
 ("DROP USER in a script", "ROLE", append(O + "bootstrap/sql.sh", "# x\necho 'DROP USER app_migrator CASCADE;' | sqlplus -S / as sysdba"), "drops a user", False),
 ("drill guard removed", "ROLE", sub(O + "bootstrap/backup.sh", "AND profile = 'APP_DRILL_PROFILE'", ""), "guarded by the DRILL_", False),
 ("acl-check lost its end marker", "ACL-CHECK", sub(O + "bootstrap/acl-check.sh", "grep -qx 'ACL-DONE accounts=7'", "grep -qx 'ACL-DONE'"), "ACL-DONE accounts=7'", False),
 ("acl-check lost the PUBLIC path", "ACL-CHECK", sub(O + "bootstrap/acl-check.sql", "UNION SELECT username, 'PUBLIC', 'PUBLIC' FROM accts", ""), "UNION SELECT username, 'PUBLIC'", False),
 ("acl-check forgot UTL_HTTP", "ACL-CHECK", sub(O + "bootstrap/acl-check.sql", "'UTL_HTTP',", ""), "UTL_HTTP among the dangerous", False),
 ("hardening stopped revoking UTL_TCP", "ACL-CHECK", sub(HD, "odcivarchar2list('UTL_TCP',", "odcivarchar2list("), "does not revoke UTL_TCP", False),
 ("alert on an unknown series", "METRICS", sub(RR, "oracledb_locks_longest_wait_seconds > 60", "oracledb_locks_nonexistent > 60"), "not in required-metrics.txt", False),
 ("orphan required metric", "METRICS", append(O + "observability/required-metrics.txt", "oracledb_orphan_total   # nothing uses it"), "no alert uses it", False),
 ("required metric no query produces", "METRICS", sub(MT, "oldest_seconds = ", "oldest_secs = "), "no query of metrics.toml produces", False),
 ("quiet case removed", "ALERT-TEST", rsub(RT, r"  - interval: 1m\n    input_series:\n      - series: 'oracledb_up\{instance=\"a\"\}'\n        values: '1x10'\n    alert_rule_test:\n      - eval_time: 10m\n        alertname: OracleDown\n        exp_alerts: \[\]\n", ""), "OracleDown has no quiet case", False),
 ("quiet case not explicit", "ALERT-TEST", sub(RT, "alertname: OracleRestarted\n        exp_alerts: []", "alertname: OracleRestarted\n        exp_alerts:\n          - exp_labels:\n              severity: warning"), "OracleRestarted: a firing case does not assert the summary", False),
 ("a firing entry with the wrong severity", "ALERT-TEST", rsub(RT, r"(alertname: OracleDown\n        exp_alerts:\n)          - exp_labels:\n              severity: critical\n              instance: a\n", r"\1          - exp_labels:\n              severity: warning\n              instance: a\n"), "OracleDown: a firing exp_alerts entry does not carry the rule\'s severity", False),
 ("a firing entry with no exp_labels", "ALERT-TEST", rsub(RT, r"(alertname: OracleDown\n        exp_alerts:\n)          - exp_labels:\n              severity: critical\n              instance: a\n", r"\1          - exp_annotations: {}\n"), "OracleDown: a firing exp_alerts entry does not carry the rule\'s severity", False),
 ("a firing entry with exp_labels null", "ALERT-TEST", rsub(RT, r"(alertname: OracleDown\n        exp_alerts:\n)          - exp_labels:\n              severity: critical\n              instance: a\n", r"\1          - exp_labels: null\n"), "OracleDown: a firing exp_alerts entry does not carry the rule\'s severity", False),
 ("a firing entry with exp_labels ~", "ALERT-TEST", rsub(RT, r"(alertname: OracleDown\n        exp_alerts:\n)          - exp_labels:\n              severity: critical\n              instance: a\n", r"\1          - exp_labels: ~\n"), "OracleDown: a firing exp_alerts entry does not carry the rule\'s severity", False),
 ("a firing entry for an alert with no rule", "ALERT-TEST", sub(RT, "alertname: OracleRestarted\n        exp_alerts: []", "alertname: OracleRestarted\n        exp_alerts: []\n      - eval_time: 10m\n        alertname: GhostAlert\n        exp_alerts:\n          - exp_labels:\n              severity: critical"), "exp_alerts names an alert with no rule: GhostAlert", False),
 ("two critical alerts share an expr", "ALERT-TEST", sub(RR, "expr: absent(oracledb_up)", "expr: oracledb_up == 0"), "share the expression", False),
 ("runbook heading missing", "RUNBOOK", sub(RB, "## OracleLongTransaction", "## Long transactions"), "is not a heading", False),
 ("pack view in runbook", "RUNBOOK", append(RB, "SELECT * FROM dba_hist_snapshot;"), "licensed-pack name", False),
 ("README lost the approval sentence", "README", sub(RM, "owner approved accepting these terms on 2026-12-08 for building this module", "owner approved something"), "owner approved accepting", False),
 ("README digest differs", "README", sub(RM, "sha256:f5a1791bf5628fd1a97e07584ff5ac5537da5021c23e70f5083f48c8fcd6476e", "sha256:00", True), "digest of image.lock", False),
 ("README lost Not proven", "README", sub(RM, "## Not proven", "## Unknown"), "## Not proven", False),
 ("live script lost the cidfile", "LIVE-LANE", sub(LV, "--cidfile", "--cid-file"), "--cidfile", False),
 ("live script removes by name", "LIVE-LANE", append(LV, "docker rm -f $name"), "by name", False),
 ("live gate moved below the trap", "LIVE-GATE", rsub(LV, r'(\n\[ "\$\{ORACLE_LIVE:-\}" = 1 \][^\n]*)(.*?\ntrap cleanup EXIT\n)', r"\2\1" + "\n"), "first statement after", False),
 ("live gate inverted (!= 1)", "LIVE-GATE", sub(LV, '"${ORACLE_LIVE:-}" = 1 ]', '"${ORACLE_LIVE:-}" != 1 ]'), "first statement after", False),
 ("live gate loses its exit", "LIVE-GATE", sub(LV, "minutes)\" >&2; exit 3; }", "minutes)\" >&2; }"), "first statement after", False),
]
GREEN = [
 ("control: the module as shipped", lambda r: None),
 ("a new table", mig(6, "CREATE TABLE IF NOT EXISTS payments (id NUMBER(19) GENERATED ALWAYS AS IDENTITY NOT NULL, note VARCHAR2(100 CHAR), CONSTRAINT payments_pk PRIMARY KEY (id));\n")),
 ("a new index", mig(6, "CREATE INDEX IF NOT EXISTS customers_name_ix ON customers (name);\n")),
 ("a destructive migration with its ack", mig(6, "-- destructive-ack: the column is unused since release 4\nALTER TABLE customers DROP COLUMN active;\n")),
 ("a longer README", append(RM, "\nMore prose about the module. Nothing in it changes a rule.")),
 ("an annotated Free-only line", append(O + "queries/stats_demo.sql", "-- free-only: a note that mentions DBMS_WORKLOAD_REPOSITORY to explain why it is refused")),
 ("a new query file", write(O + "queries/q2.sql", "SELECT id FROM customers WHERE email = :email;\n")),
 ("a statement that begins with a hint comment", write(O + "queries/q2.sql", "/*+ APPEND */ INSERT INTO customers (email, name) SELECT email, name FROM customers WHERE 1 = 0;\n")),
 ("a hint-first migration", mig(6, "/*+ APPEND */ INSERT INTO customers (email, name) VALUES ('h@x.test', 'H');\n")),
 ("a block comment that spans lines", mig(6, "/* one\n   two */\nCREATE TABLE IF NOT EXISTS t6 (a NUMBER(1));\n")),
 ("UPDATE ... SET on its own line", mig(6, "UPDATE customers\n SET name = 'x'\n WHERE id = 1;\n")),
 ("a CHECK with IN on its own line", mig(6, "ALTER TABLE orders ADD CONSTRAINT c6 CHECK (status\n IN ('open', 'paid'));\n")),
 ("DESC on its own line", mig(6, "CREATE INDEX IF NOT EXISTS i6 ON customers (name\nDESC);\n")),
 ("START WITH / CONNECT BY lines", mig(6, "CREATE VIEW IF NOT EXISTS v6 AS SELECT 1 AS n FROM dual\nSTART WITH 1 = 1\nCONNECT BY LEVEL < 3;\n")),
 ("INSERT ... SELECT with SELECT on its own line", mig(6, "INSERT INTO customers (email, name)\nSELECT email, name FROM customers WHERE 1 = 0;\n")),
 ("a semicolon inside a string that does not end the line", mig(6, "INSERT INTO customers (email, name) VALUES ('a;b', 'c');\n")),
 ("a refused name inside a string literal", write(O + "queries/q2.sql", "SELECT 'DBMS_WORKLOAD_REPOSITORY and INMEMORY and -- x' FROM dual;\n")),
 ("free-only excuses a pack name, per name", write(O + "queries/q2.sql", "SELECT 1 FROM dual; -- DBMS_WORKLOAD_REPOSITORY free-only: Free licence covers it\n")),
 ("DBMS_CRYPTO.ENCRYPT is not Advanced Security", mig(6, "CREATE VIEW IF NOT EXISTS v6 AS SELECT DBMS_CRYPTO.ENCRYPT(a, 1, 2) AS c FROM dual;\n")),
 ("a destructive migration whose ack is a real comment", mig(6, "-- destructive-ack: unused since release 4\nDROP TABLE IF EXISTS payments;\n")),
 ("repo.yaml in flow style", write("repo.yaml", 'units:\n  - { id: "oracle", kind: "database", language: "oracle", path: "oracle" }\n')),
 ("repo.yaml in block style with reordered keys", write("repo.yaml", 'units:\n  - path: "oracle"\n    language: "oracle"\n    kind: "database"\n    id: "oracle"\n')),
 ("a comment added to a script", append(O + "bootstrap/lib.sh", "# a harmless comment")),
]
GREEN[5] = ("an annotated Free-only line", append(O + "queries/stats_demo.sql", "SELECT 1 FROM dual; -- free-only: DBMS_WORKLOAD_REPOSITORY is named here to explain why the module refuses it"))
# a lock edit is also visible to README (it carries the tag and digest of the lock): named, so a surprise rule still fails the case
ALSO = {"CLOSED-WORLD the executor file is gone": ("MIGRATION",), "CLOSED-WORLD Makefile missing": ("MAKEFILE",), "FORBIDDEN-FEATURE Partitioning in a migration": ("MIGRATION",), "MIGRATION INMEMORY after a dash literal": ("FORBIDDEN-FEATURE",), "MIGRATION INMEMORY after a q-quoted literal": ("FORBIDDEN-FEATURE",), "MIGRATION PARTITION BY after a block comment": ("FORBIDDEN-FEATURE",), "MIGRATION a hint naming a refused feature": ("FORBIDDEN-FEATURE",), "SQL-SYNTAX unterminated string": ("MIGRATION",), "FORBIDDEN-FEATURE ASH view in the runbook": ("RUNBOOK",), "RUNBOOK pack view in runbook": ("FORBIDDEN-FEATURE",), "IMAGE-PIN lock tag latest": ("README",), "IMAGE-PIN lite variant": ("README",), "IMAGE-PIN a repackaged image": ("README",)}
def label_ok(l): return (not SEL) or re.search(SEL, l)
REG = []   # (label, kind, payload)
for n, f in GREEN: REG.append((n, "green", f))
for n, rule, mut, frag, mo in RED: REG.append(("%s %s" % (rule, n), "red", (rule, mut, frag, mo)))
RUN = [  # (label, executor exit code, does the fake ledger delete find the row, mutation of migrate.sh or None, expected violations substring or None)
 ("exit 0: the ledger row becomes applied", 0, 1, None, None),
 ("exit 1 (a statement failed): the started row STAYS, dirty", 1, 1, None, None),
 ("exit 2 (refused input): nothing ran, the started row is removed", 2, 1, None, None),
 ("exit 3 (cannot connect): nothing ran, the started row is removed", 3, 1, None, None),
 ("exit 137 (killed JVM): outcome unknown, the started row STAYS", 137, 1, None, None),
 ("exit 3 but the cleanup finds no row: refuses and says dirty", 3, 0, None, None),
 ("MUTANT every failure cleans the row (a failed statement would hide)", 1, 1, ('[ "$rc" -eq 2 ] || [ "$rc" -eq 3 ]', '[ "$rc" -ne 0 ]'), "removed the row of a statement that failed"),
 ("MUTANT nothing ever cleans the row (a closed port leaves a false DIRTY)", 3, 1, ('[ "$rc" -eq 2 ] || [ "$rc" -eq 3 ]', '[ "$rc" -eq 98 ]'), "left the row"),
 ("MUTANT the cleanup result is not checked", 3, 0, ('[ "$cleared" = "DELETED=1" ] ||', 'true ||'), "claimed success"),
 ("MUTANT a killed JVM counts as nothing ran", 137, 1, ('[ "$rc" -eq 2 ] || [ "$rc" -eq 3 ]', '[ "$rc" -ge 2 ]'), "removed the row of a statement that failed"),
]
for lab, rc, dele, mutn, viol in RUN: REG.append(("run: migrate.sh " + lab, "run", (rc, dele, mutn, viol)))
REG.append(("meta: every rule has a mutation", "meta1", None))
REG.append(("meta: the count hook equals the run", "meta2", None))
REG.append(("meta: a filter matching nothing fails", "meta3", None))
NFULL = sum(1 for (_l, _k, _p) in REG if not (_k == "red" and _p[3] and not MF))     # the cases THIS run reports: manifest-only ones count only where module.json exists
if CNT == "1":
    print("would run: %d ok" % NFULL); sys.exit(0)
if SEL and not any(label_ok(l) for l, _, _ in REG):
    print("SELFTEST_ONLY=%r matched no case" % SEL); sys.exit(1)
ok = bad = skipped = 0
def say(good, label, why=""):
    global ok, bad
    if good: ok += 1; print("ok   " + label)
    else: bad += 1; print("FAIL " + label + (" :: " + why if why else ""))
# build the copies
jobs = []; batch = []
for i, (label, kind, pay) in enumerate(REG):
    if kind not in ("green", "red") or not label_ok(label): continue
    if kind == "red" and pay[3] and not MF: skipped += 1; continue
    root = os.path.join(T, "c%d" % i); shutil.copytree(MOD, root, ignore=shutil.ignore_patterns("__pycache__"))
    before = digest(root)
    mut = pay if kind == "green" else pay[1]
    try: mut(root)
    except SystemExit as e: say(False, label, "the mutation could not apply: %s" % e); continue
    if label.startswith("control") and digest(root) != before: say(False, label, "control changed"); continue
    if not label.startswith("control") and digest(root) == before: say(False, label, "the mutation changed nothing"); continue
    only = "" if kind == "green" else pay[0]
    jobs.append((label, kind, pay, root)); batch.append("%s\t%d\t%s" % (root, 1 if MF else 0, ""))
res = {}
if batch:
    bf = os.path.join(T, "batch.txt"); open(bf, "w").write("\n".join(batch) + "\n")
    p = subprocess.run(["bash", CHECK, "--batch", bf], capture_output=True, text=True)
    cur = None
    for l in p.stdout.splitlines():
        if l.startswith("== "): cur = l[3:]; res[cur] = []
        elif cur is not None: res[cur].append(l)
    if p.returncode != 0 or len(res) != len(batch): print("batch run failed rc=%d: %s" % (p.returncode, p.stderr[-400:])); sys.exit(1)
for label, kind, pay, root in jobs:
    fs = res.get(root, [])
    if kind == "green": say(not fs, label, "; ".join(fs[:3]))
    else:
        rule, _, frag, _ = pay
        hit = [f for f in fs if f.startswith("FAIL %s:" % rule) and frag in f]
        other = {f.split(":")[0] for f in fs} - {"FAIL " + rule} - {"FAIL " + a for a in ALSO.get(label, ())}
        say(bool(hit) and not other, label, "wanted %s ~ %r, got %s" % (rule, frag, "; ".join(fs[:3]) or "nothing"))
        if hit and not other: print("MUTATION-RED: %s" % label)
shutil.rmtree(T + "/batch.txt", ignore_errors=True)
FAKE_SQLPLUS = "#!/usr/bin/env bash\necho LOCKED\ncat >/dev/null\n"
FAKE_JAVA = "#!/usr/bin/env bash\ncat >/dev/null\necho 'fake executor output'\nexit ${FAKE_RC:-0}\n"
FAKE_LIB = r'''ORA_SVC=fake:1521/X
read_secret() { cat "$1"; }
ora() { local sql; sql=$(cat); printf '%s :: %s\n--\n' "$1" "$sql" >>"$FAKE_LOG"
  case $sql in *LEDGER_OK*) echo LEDGER_OK;; *"BEGIN DELETE"*) [ "${FAKE_DELETE:-1}" = 1 ] && echo "DELETED=1" || echo "DELETED=0";; esac; return 0; }
'''
def run_case(label, pay):
    rc, dele, mutn, viol = pay
    d = os.path.join(T, "run_%d" % abs(hash(label))); os.makedirs(d + "/home/jdk/bin"); os.makedirs(d + "/bin"); os.makedirs(d + "/mig"); os.makedirs(d + "/sec")
    for f, body in (("bin/sqlplus", FAKE_SQLPLUS), ("home/jdk/bin/java", FAKE_JAVA)): open(os.path.join(d, f), "w").write(body); os.chmod(os.path.join(d, f), 0o755)
    open(d + "/lib.sh", "w").write(FAKE_LIB); open(d + "/sec/oracle_migrator_password", "w").write("x"); open(d + "/sec/oracle_ledger_password", "w").write("x")
    open(d + "/mig/0001_a.sql", "w").write("CREATE TABLE IF NOT EXISTS a (n NUMBER(1));\n")
    src = open(os.path.join(MOD, "oracle/bootstrap/migrate.sh")).read()
    src = src.replace(". /bootstrap/lib.sh", ". " + d + "/lib.sh").replace("/bootstrap/oracle_sql.py", os.path.join(MOD, "oracle/bootstrap/oracle_sql.py")).replace("/bootstrap/Exec.java", "Exec.java")
    src = src.replace("[ -f /bootstrap/grants.sql ]", "false")
    if mutn:
        if src.count(mutn[0]) != 1: return ["the mutation anchor %r occurs %d times" % (mutn[0][:30], src.count(mutn[0]))]
        src = src.replace(mutn[0], mutn[1])
    open(d + "/migrate.sh", "w").write(src)
    env = dict(os.environ, PATH=d + "/bin:" + os.environ.get("PATH", ""), ORACLE_HOME=d + "/home", MIGRATIONS_DIR=d + "/mig", SECRETS_DIR=d + "/sec", FAKE_RC=str(rc), FAKE_DELETE=str(dele), FAKE_LOG=d + "/log")
    open(d + "/log", "w").write("")
    p = subprocess.run(["bash", d + "/migrate.sh"], capture_output=True, text=True, env=env, timeout=60)
    log = open(d + "/log").read(); out = p.stdout + p.stderr
    deleted = "DELETE FROM app_meta.schema_migrations" in log; applied = "SET state = 'applied'" in log; started = "'started');" in log
    v = []
    if not started: v.append("the started row was never written (the harness is vacuous)")
    if rc == 0:
        if p.returncode != 0 or not applied or deleted: v.append("a successful executor did not end applied")
    else:
        if p.returncode == 0 or applied: v.append("a failed executor was reported as success")
        if rc in (2, 3):
            if dele == 1 and not deleted: v.append("an executor that ran nothing (exit %d) left the row" % rc)
            if dele == 1 and "did not run" not in out: v.append("exit %d did not say that nothing ran" % rc)
            if dele == 0 and "could not be removed" not in out: v.append("a failed cleanup claimed success")
        else:
            if deleted: v.append("removed the row of a statement that failed (exit %d)" % rc)
            if "(dirty)" not in out: v.append("exit %d did not say dirty" % rc)
    if viol and viol == "left the row" and any("left the row" in x for x in v): return v
    return v
for label, kind, pay in REG:
    if kind == "run" and label_ok(label):
        try: v = run_case(label, pay)
        except Exception as e: say(False, label, "harness error: %r" % (e,)); continue
        viol = pay[3]
        if viol is None: say(not v, label, "; ".join(v[:3]))
        else: say(bool(v) and any(viol in x for x in v) , label, "the mutant was NOT caught (violations %r)" % v)
        if viol is not None and v and any(viol in x for x in v): print("MUTATION-RED: %s" % label)
for label, kind, pay in REG:
    if kind == "meta1" and label_ok(label):
        rules = {r for _, r, *_ in RED}
        want = {"MODULE-JSON", "CLOSED-WORLD", "IMAGE-PIN", "STALE", "SECRETS", "HARDENING", "NO-PORTS", "FORBIDDEN-FEATURE", "SQL-SYNTAX", "MIGRATION", "ROLE", "ACL-CHECK", "METRICS", "ALERT-TEST", "RUNBOOK", "README", "MAKEFILE", "REPO-YAML", "LIVE-LANE", "LIVE-GATE"}
        doc = set(re.findall(r"^#   ([A-Z-]+) ", open(CHECK).read(), flags=re.M)) if os.path.isfile(CHECK) else set()
        say(rules == want and want <= doc, label, "mutated %s, documented %s" % (sorted(rules ^ want), sorted(want - doc)))
    if kind == "meta2" and label_ok(label):
        p = subprocess.run(["bash", SELF], capture_output=True, text=True, env=dict(os.environ, SELFTEST_COUNT_ONLY="1"))
        last = (p.stdout.strip().splitlines() or [""])[-1]; say(last == "would run: %d ok" % NFULL, label, "hook said %r, registry holds %d" % (last, NFULL))
    if kind == "meta3" and label_ok(label):
        p = subprocess.run(["bash", SELF], capture_output=True, text=True, env=dict(os.environ, SELFTEST_ONLY="zz-no-such-case-zz"))
        say(p.returncode != 0 and "matched no case" in p.stdout, label, "rc=%d out=%r" % (p.returncode, p.stdout[:80]))
if SEL:
    print("filtered run: %d of %d selected, %d passed, %d failed" % (ok + bad, NFULL, ok, bad)); sys.exit(1 if bad else 0)
if skipped: print("skipped %d manifest-only cases (assembled repository)" % skipped)
print("%d ok, %d failed" % (ok, bad)); sys.exit(1 if bad else 0)
PY
