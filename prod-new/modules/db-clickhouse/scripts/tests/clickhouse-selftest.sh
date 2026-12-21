#!/usr/bin/env bash
# clickhouse-selftest.sh - hermetic: drives scripts/clickhouse-check.sh over scratch copies of the real module, one or more mutations per rule
# (including the bypasses reviewers found elsewhere: other spellings of a grant, flow-style ports, a duplicate config key, an ALTER-added
# column, an unlisted file the server would read...). Each mutation is asserted APPLIED (the tree differs afterwards) and must turn its
# rule RED; the unmutated control must be green. One python process checks every copy (--batch), so the suite stays well under 15 s.
# bash, python3 and coreutils only; no docker. Prints `N ok, M failed`; exit 1 on any failure.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
MOD=$(cd "$HERE/../.." && pwd)
CHECK=$MOD/scripts/clickhouse-check.sh
if [ -f "$MOD/module.json" ]; then MF=1; echo "manifest cases: run"; else MF=0; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ "${SELFTEST_ANNOUNCE_ONLY:-}" = 1 ] && exit 0
T=$(mktemp -d "${TMPDIR:-/tmp}/clickhouse-selftest.XXXXXX"); trap 'rm -rf "$T"' EXIT
python3 -I - "$MOD" "$CHECK" "$T" "$MF" "$HERE/$(basename "$0")" <<'PY'
import hashlib, os, re, shutil, subprocess, sys
MOD, CHECK, T, MF = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"
SELF = sys.argv[5]
C = "clickhouse/"
def tree_digest(root):
    # stat based (the copies are hardlinks, and every mutation helper replaces the inode): path, mode, size, inode, link target
    h = hashlib.sha256()
    for dp, dn, fn in sorted(os.walk(root)):
        dn.sort()
        for f in sorted(fn):
            p = os.path.join(dp, f); st = os.lstat(p)
            h.update(("%s %o %d %d %s\n" % (p[len(root):], st.st_mode, st.st_size, st.st_ino, os.readlink(p) if os.path.islink(p) else "")).encode())
    return h.hexdigest()
def own(p):
    """break a hardlink to the pristine tree before writing"""
    if os.path.exists(p) and os.lstat(p).st_nlink > 1:
        b = open(p, "rb").read(); m = os.stat(p).st_mode; os.unlink(p); open(p, "wb").write(b); os.chmod(p, m)
def sub(rel, old, new, all_=False):
    def f(root):
        p = os.path.join(root, rel); own(p); s = open(p).read()
        if old not in s: raise SystemExit("mutation anchor not found in %s: %r" % (rel, old))
        open(p, "w").write(s.replace(old, new) if all_ else s.replace(old, new, 1))
    return f
def append(rel, text):
    def f(root): own(os.path.join(root, rel)); open(os.path.join(root, rel), "a").write(text + "\n")
    return f
def write(rel, text):
    def f(root):
        p = os.path.join(root, rel); os.makedirs(os.path.dirname(p), exist_ok=True); own(p); open(p, "w").write(text)
    return f
def rename(a, b):
    def f(root): os.rename(os.path.join(root, a), os.path.join(root, b))
    return f
def chmod(rel, mode):
    def f(root): own(os.path.join(root, rel)); os.chmod(os.path.join(root, rel), mode)
    return f
def symlink(rel, target):
    def f(root): os.symlink(target, os.path.join(root, rel))
    return f
CO, DC = C + "compose.yml", C + "bootstrap/dc.sh"
HX, UX, RS = C + "conf/config.d/10-hardening.xml", C + "conf/users.d/10-users.xml", C + "bootstrap/10-roles.sql"
M1, M4 = C + "migrations/0001_events.sql", C + "migrations/0004_events_add_country.sql"
MUT = [
 ("image digest differs from image.lock", "IMAGE-PIN", sub(CO, "sha256:7a5c190c9cc3", "sha256:aaaaaaaaaaaa", True)),
 ("image.lock tag latest", "IMAGE-PIN", sub(C + "image.lock", "clickhouse.tag = 26.8.45.6", "clickhouse.tag = latest")),
 ("image.lock stale", "STALE", sub(C + "image.lock", "verified_utc = 2026-12-07", "verified_utc = 2020-01-01")),
 ("cap_drop emptied", "HARDENING", sub(CO, "cap_drop: [ALL]", "cap_drop: []")),
 ("read_only false", "HARDENING", sub(CO, "read_only: true", "read_only: false")),
 ("root user", "HARDENING", sub(CO, 'user: "101:101"', 'user: "0:0"')),
 ("privileged key", "HARDENING", sub(CO, "    read_only: true", "    privileged: true\n    read_only: true")),
 ("network_mode host", "HARDENING", sub(CO, 'network_mode: "service:clickhouse"', "network_mode: host")),
 ("no pids_limit", "HARDENING", sub(CO, "    pids_limit: 200\n", "")),
 ("extra volume mount", "HARDENING", sub(CO, "      - policy_verdict:/verdict:ro\n", "      - policy_verdict:/verdict:ro\n      - /var/run/docker.sock:/var/run/docker.sock\n")),
 ("conf mounted writable", "HARDENING", sub(CO, "10-hardening.xml:ro", "10-hardening.xml")),
 ("healthcheck without TLS verification", "HARDENING", sub(C + "bootstrap/healthcheck.sh", "verificationMode>strict", "verificationMode>none")),
 ("restart policy", "HARDENING", sub(CO, "        condition: service_completed_successfully\n    restart: \"no\"", "        condition: service_completed_successfully\n    restart: always")),
 ("plaintext-ish port published to all interfaces", "PORTS", sub(CO, '"127.0.0.1:${CLICKHOUSE_HTTPS_PORT:-}:8443"', '"0.0.0.0:${CLICKHOUSE_HTTPS_PORT:-}:8443"')),
 ("flow-style ports with a plaintext port", "PORTS", sub(CO, '    ports:\n      - "127.0.0.1:${CLICKHOUSE_NATIVE_PORT:-}:9440"\n      - "127.0.0.1:${CLICKHOUSE_HTTPS_PORT:-}:8443"', '    ports: ["8123:8123"]')),
 ("password in environment", "SECRETS", sub(CO, "      HOME: /tmp\n    tmpfs: [\"/tmp\", \"/var/log", "      HOME: /tmp\n      CLICKHOUSE_PASSWORD: hunter22x\n    tmpfs: [\"/tmp\", \"/var/log")),
 ("password assignment in a script", "SECRETS", append(DC, "DB_PASS" + "WORD=abc" + "def123456")),
 ("credentialed URL in the client doc", "SECRETS", append(C + "CLIENT.md", "clickhouse://app_rw:realsecret99@host:9440/app")),
 ("example secret holds a real-looking value", "SECRETS", write(C + "secrets/ch_app_ro_password.example", "change-me\nrealpassword0123456789abcdef\n")),
 ("literal password in XML", "SECRETS", sub(UX, "<quota>default</quota>", "<quota>default</quota><password>hunter2222</password>")),
 ("secret declared with a different path", "SECRETS", sub(CO, "/ch_ca\" }", "/other_ca\" }")),
 ("plaintext tcp_port back", "CONF", sub(HX, '<tcp_port remove="1"/>', "<tcp_port>9000</tcp_port>")),
 ("http_port back", "CONF", sub(HX, '<http_port remove="1"/>', "<http_port>8123</http_port>")),
 ("mysql_port not removed", "CONF", sub(HX, '    <mysql_port remove="1"/>\n', "")),
 ("duplicate key (last wins)", "CONF", sub(HX, "<max_connections>512</max_connections>", "<max_connections>512</max_connections><max_connections>9999</max_connections>")),
 ("allow_no_password on", "CONF", sub(HX, "<allow_no_password>0</allow_no_password>", "<allow_no_password>1</allow_no_password>")),
 ("unknown element", "CONF", sub(HX, "<timezone>UTC</timezone>", "<timezone>UTC</timezone><custom_x>1</custom_x>")),
 ("key under the wrong section", "CONF", sub(HX, "<parts_to_throw_insert>300</parts_to_throw_insert>", "")),
 ("setting changed in config only", "CONF", sub(HX, "<parts_to_throw_insert>300</parts_to_throw_insert>", "<parts_to_throw_insert>30000</parts_to_throw_insert>")),
 ("settings.table edited", "CONF", sub(C + "conf/settings.table", "mergetree\tparts_to_throw_insert\t300", "mergetree\tparts_to_throw_insert\t3000")),
 ("default account kept with an empty password", "CONF", sub(UX, '<default remove="1"/>', "<default><password></password></default>")),
 ("admin reachable from anywhere", "CONF", sub(UX, "<ip>127.0.0.1</ip>", "<ip>::/0</ip>")),
 ("admin network list widened (second ip)", "CONF", sub(UX, "<ip>127.0.0.1</ip>", "<ip>127.0.0.1</ip><ip>0.0.0.0/0</ip>")),
 ("access_management for a second account", "CONF", sub(UX, "</users>", "<other><access_management>1</access_management></other></users>")),
 ("ill-formed XML", "CONF", append(HX, "<broken")),
 ("TLS 1.1 allowed", "CONF", sub(HX, "sslv2,sslv3,tlsv1,tlsv1_1", "sslv2,sslv3,tlsv1")),
 ("client verification none", "TLS", sub(C + "bootstrap/lib.sh", "<verificationMode>strict", "<verificationMode>none")),
 ("client accepts any certificate", "TLS", append(C + "bootstrap/backup.sh", "clickhouse-client --config-file \"$cnf\" --accept-invalid-certificate -q 'SELECT 1'")),
 ("client without a config file", "TLS", append(C + "bootstrap/backup.sh", "clickhouse-client -q 'SELECT 1'")),
 ("tls-init CA lives ten years", "TLS", sub(C + "bootstrap/tls-init.sh", "-days 30 -subj", "-days 3650 -subj")),
 ("mk_cnf accepts another mode", "TLS", sub(C + "bootstrap/lib.sh", '[ "$mode" = tcp ] ||', '[ "$mode" = tcp ] || [ "$mode" = socket ] ||')),
 ("mk_cnf output world-readable", "TLS", sub(C + "bootstrap/lib.sh", "umask 077", "umask 000")),
 ("read-only role widened to *.*", "ROLE", sub(RS, "GRANT SELECT ON app.* TO r_app_ro;", "GRANT SELECT ON *.* TO r_app_ro;")),
 ("GRANT ALL for the writer", "ROLE", sub(RS, "GRANT SELECT, INSERT ON app.* TO r_app_rw;", "GRANT ALL ON app.* TO r_app_rw;")),
 ("lowercase quoted grant option", "ROLE", sub(RS, "GRANT SELECT ON app.* TO r_app_ro;", "grant select on `app`.* to `r_app_ro` with grant option;")),
 ("writer may drop tables", "ROLE", sub(RS, "GRANT SELECT, INSERT ON app.* TO r_app_rw;", "GRANT SELECT, INSERT, DROP TABLE ON app.* TO r_app_rw;")),
 ("ledger account may drop the ledger (same privilege union)", "ROLE", sub(RS, "GRANT SELECT, INSERT ON app_meta.schema_migrations TO r_ledger;", "GRANT SELECT, INSERT, DROP TABLE ON app_meta.schema_migrations TO r_ledger;")),
 ("migrator may touch the ledger database", "ROLE", sub(RS, "ALTER COMMENT COLUMN, SELECT, INSERT ON app.* TO r_migrator;", "ALTER COMMENT COLUMN, SELECT, INSERT ON app_meta.* TO r_migrator;")),
 ("monitor reads application data", "ROLE", sub(RS, "GRANT SELECT ON system.metrics TO r_monitor;", "GRANT SELECT ON app.* TO r_monitor;")),
 ("plaintext password for an account", "ROLE", sub(RS, "IDENTIFIED WITH sha256_hash BY {pw_app_ro:String}", "IDENTIFIED WITH plaintext_password BY 'x'")),
 ("account without password", "ROLE", sub(RS, "IDENTIFIED WITH sha256_hash BY {pw_monitor:String}", "NOT IDENTIFIED")),
 ("profile applied to ALL", "ROLE", sub(RS, "max_rows_to_read = 100000000 MAX 100000000 TO app_ro;", "max_rows_to_read = 100000000 MAX 100000000 TO ALL;")),
 ("CONST dropped from the read-only profile", "ROLE", sub(RS, "readonly = 1 CONST, max_memory_usage = 536870912", "readonly = 1, max_memory_usage = 536870912")),
 ("backdoor account appended", "ROLE", append(RS, "CREATE USER OR REPLACE backdoor IDENTIFIED WITH sha256_hash BY {pw_x:String} HOST ANY;")),
 ("privilege SQL in a shell file", "ROLE", append(C + "bootstrap/backup.sh", "clickhouse-client --config-file \"$cnf\" -q \"GRANT ALL ON *.* TO backup\"")),
 ("compose override file", "TREE", write(C + "compose.override.yml", "services: {}\n")),
 ("extra XML the server would read", "TREE", write(C + "conf/users.d/99-extra.xml", "<clickhouse/>\n")),
 ("unlisted .env file", "TREE", write(C + ".env", "COMPOSE_FILE=evil.yml\n")),
 ("symlink in the unit", "TREE", symlink(C + "conf/link.xml", "/etc/passwd")),
 ("rogue script placed by scripts/**", "TREE", write("scripts/rogue.sh", "echo hi\n")),
 ("bare docker compose in a script", "COMPOSE", append(C + "bootstrap/sql.sh", "docker compose up -d")),
 ("dc drops --env-file", "COMPOSE", sub(C + "bootstrap/lib.sh", "--env-file /dev/null ", "")),
 ("dc keeps COMPOSE_* from the caller", "COMPOSE", sub(C + "bootstrap/lib.sh", 'COMPOSE_*) un+=(-u "$v");;', 'COMPOSE_NONE_*) un+=(-u "$v");;')),
 ("migration gap", "MIGRATION", rename(C + "migrations/0003_events_hourly_mv.sql", C + "migrations/0005_events_hourly_mv.sql")),
 ("two statements in one migration", "MIGRATION", append(M4, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS c2 String;")),
 ("GRANT in a migration", "MIGRATION", write(M4, "GRANT SELECT ON app.* TO app_ro;\n")),
 ("DROP in a migration", "MIGRATION", write(M4, "ALTER TABLE app.events DROP COLUMN country;\n")),
 ("mutation in a migration", "MIGRATION", write(M4, "ALTER TABLE app.events DELETE WHERE tenant_id = 1;\n")),
 ("migration touches the ledger", "MIGRATION", write(M4, "ALTER TABLE app_meta.schema_migrations ADD COLUMN x UInt8;\n")),
 ("migration in another database", "MIGRATION", write(M4, "ALTER TABLE other.events ADD COLUMN x UInt8;\n")),
 ("CREATE DATABASE in a migration", "MIGRATION", write(M4, "CREATE DATABASE IF NOT EXISTS evil;\n")),
 ("runner loses its lock", "MIGRATION", sub(C + "bootstrap/migrate.sh", "migration_lock", "migration_lck", True)),
 ("runner loses the dirty state", "MIGRATION", sub(C + "bootstrap/migrate.sh", "DIRTY", "OK", True)),
 ("runner stops reading stdin from /dev/null", "MIGRATION", sub(C + "bootstrap/migrate.sh", "</dev/null", "", True)),
 ("fact table without TTL", "SCHEMA", sub(M1, "TTL event_time + INTERVAL 13 MONTH DELETE\n", "")),
 ("day-level partitions", "SCHEMA", sub(M1, "PARTITION BY toYYYYMM(event_time)", "PARTITION BY toYYYYMMDD(event_time)")),
 ("float money column", "SCHEMA", sub(M1, "amount      Decimal(18, 4),", "amount      Float64,")),
 ("ALTER-added float money column", "SCHEMA", write(M4, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS total_price Float64;\n")),
 ("ORDER BY tuple()", "SCHEMA", sub(M1, "ORDER BY (tenant_id, event_type, event_time, event_id)", "ORDER BY tuple()")),
 ("materialized view without TO", "SCHEMA", sub(C + "migrations/0003_events_hourly_mv.sql", " TO app.events_hourly AS", " ENGINE = SummingMergeTree ORDER BY tenant_id AS")),
 ("projection removed", "SCHEMA", sub(M1, "    PROJECTION by_user (SELECT * ORDER BY user_id, event_time),\n", "")),
 ("skip index removed", "SCHEMA", sub(M1, "    INDEX idx_session session_id TYPE bloom_filter(0.01) GRANULARITY 4\n", "    INDEX idx_x amount TYPE minmax GRANULARITY 4\n")),
 ("engine outside the allowlist", "SCHEMA", sub(C + "migrations/0002_events_hourly.sql", "ENGINE = SummingMergeTree", "ENGINE = Log")),
 ("MODIFY TTL in a normal migration (the 600000-rows-to-0 bypass)", "MIGRATION", write(M4, "ALTER TABLE app.events MODIFY TTL event_time + INTERVAL 1 DAY;\n")),
 ("REMOVE TTL", "MIGRATION", write(M4, "ALTER TABLE app.events REMOVE TTL;\n")),
 ("CLEAR COLUMN", "MIGRATION", write(M4, "ALTER TABLE app.events CLEAR COLUMN amount IN PARTITION 202601;\n")),
 ("REPLACE PARTITION", "MIGRATION", write(M4, "ALTER TABLE app.events REPLACE PARTITION 202601 FROM app.events_hourly;\n")),
 ("MOVE PARTITION", "MIGRATION", write(M4, "ALTER TABLE app.events MOVE PARTITION 202601 TO DISK 'backups';\n")),
 ("DROP PARTITION", "MIGRATION", write(M4, "ALTER TABLE app.events DROP PARTITION 202601;\n")),
 ("DETACH PARTITION", "MIGRATION", write(M4, "ALTER TABLE app.events DETACH PARTITION 202601;\n")),
 ("MODIFY COLUMN", "MIGRATION", write(M4, "ALTER TABLE app.events MODIFY COLUMN amount Decimal(18, 2);\n")),
 ("second action smuggled after an allowed one", "MIGRATION", write(M4, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS c2 String, MODIFY TTL event_time + INTERVAL 1 DAY;\n")),
 ("materialized view with DEFINER and SQL SECURITY", "MIGRATION", sub(C + "migrations/0003_events_hourly_mv.sql", " TO app.events_hourly AS", " TO app.events_hourly DEFINER = root SQL SECURITY DEFINER AS")),
 ("materialized view reading a table function", "SCHEMA", sub(C + "migrations/0003_events_hourly_mv.sql", "FROM app.events", "FROM url('http://x/y', CSV, 'tenant_id UInt32')")),
 ("materialized view reading a subquery", "SCHEMA", sub(C + "migrations/0003_events_hourly_mv.sql", "FROM app.events", "FROM (SELECT * FROM app.events)")),
 ("CREATE TABLE AS table function", "SCHEMA", write(M4, "CREATE TABLE IF NOT EXISTS app.x ENGINE = MergeTree ORDER BY tenant_id AS SELECT * FROM s3('u');\n")),
 ("table SETTINGS storage_policy", "SCHEMA", sub(C + "migrations/0002_events_hourly.sql", "SETTINGS ttl_only_drop_parts = 1;", "SETTINGS ttl_only_drop_parts = 1, storage_policy = 'x';")),
 ("table SETTINGS disk = disk(...)", "SCHEMA", sub(C + "migrations/0002_events_hourly.sql", "SETTINGS ttl_only_drop_parts = 1;", "SETTINGS disk = disk(type = local, path = '/tmp/');")),
 ("destructive file without a guard line", "MIGRATION", write(C + "migrations/0005_x_destructive.sql", "ALTER TABLE app.events MODIFY TTL event_time + INTERVAL 1 DAY;\n")),
 ("destructive file that is not an ALTER action of the list", "MIGRATION", write(C + "migrations/0005_x_destructive.sql", "-- guard: app.events\nALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String;\n")),
 ("runner loses its default refusal of destructive files", "MIGRATION", sub(C + "bootstrap/migrate.sh", "refused by default", "allowed", True)),
 ("migrator regains ALTER TTL", "ROLE", sub(RS, "ALTER COMMENT COLUMN, SELECT, INSERT ON app.* TO r_migrator;", "ALTER COMMENT COLUMN, ALTER TTL, SELECT, INSERT ON app.* TO r_migrator;")),
 ("PARTITION BY a high-cardinality column", "SCHEMA", sub(M1, "PARTITION BY toYYYYMM(event_time)", "PARTITION BY event_id")),
 ("PARTITION BY a tuple with a user column", "SCHEMA", sub(M1, "PARTITION BY toYYYYMM(event_time)", "PARTITION BY (toYYYYMM(event_time), user_id)")),
 ("PARTITION BY toStartOfInterval one day", "SCHEMA", sub(M1, "PARTITION BY toYYYYMM(event_time)", "PARTITION BY toStartOfInterval(event_time, INTERVAL 1 DAY)")),
 ("TTL of one second", "SCHEMA", sub(M1, "INTERVAL 13 MONTH DELETE", "INTERVAL 1 SECOND DELETE")),
 ("TTL moving data to another disk", "SCHEMA", sub(M1, "INTERVAL 13 MONTH DELETE", "INTERVAL 13 MONTH TO DISK 'backups'")),
 ("TTL shorter than the minimum retention", "SCHEMA", sub(M1, "INTERVAL 13 MONTH DELETE", "INTERVAL 1 DAY DELETE")),
 ("PRIMARY KEY tuple()", "SCHEMA", sub(M1, "ORDER BY (tenant_id, event_type, event_time, event_id)", "PRIMARY KEY tuple()\nORDER BY (tenant_id, event_type, event_time, event_id)")),
 ("ORDER BY leading columns changed", "SCHEMA", sub(M1, "ORDER BY (tenant_id, event_type, event_time, event_id)", "ORDER BY (event_type, tenant_id, event_time, event_id)")),
 ("ORDER BY a function of a column", "SCHEMA", sub(M1, "ORDER BY (tenant_id, event_type, event_time, event_id)", "ORDER BY (tenant_id, event_type, event_time, intHash64(event_id))")),
 ("constraint MAX removed from a profile", "ROLE", sub(RS, "max_execution_time = 30 MAX 30, async_insert", "max_execution_time = 30, async_insert")),
 ("extra setting in a profile", "ROLE", sub(RS, "max_execution_time = 5 MAX 5 TO monitor", "max_execution_time = 5 MAX 5, max_threads = 2 TO monitor")),
 ("CHANGEABLE_IN_READONLY on the read-only profile", "ROLE", sub(RS, "readonly = 1 CONST, max_memory_usage = 536870912", "readonly = 1 CHANGEABLE_IN_READONLY, max_memory_usage = 536870912")),
 ("quota deleted", "ROLE", sub(RS, "CREATE QUOTA OR REPLACE q_app_ro FOR INTERVAL 1 hour MAX queries = 100000, errors = 1000, read_rows = 10000000000, execution_time = 3600 TO app_ro;", "")),
 ("quota limit raised", "ROLE", sub(RS, "queries = 100000, errors = 1000", "queries = 99999999, errors = 1000")),
 ("expectation names a missing skip index", "EXPLAIN", sub(C + "gates/expect/events_by_session.json", "idx_session", "idx_nope")),
 ("expectation names a missing projection", "EXPLAIN", sub(C + "gates/expect/events_by_user.json", '"by_user"', '"by_nobody"', True)),
 ("keys are not an ORDER BY prefix", "EXPLAIN", sub(C + "gates/expect/events_by_tenant_type_range.json", '["tenant_id", "event_type", "event_time"]', '["event_type", "tenant_id"]')),
 ("query without an expectation", "EXPLAIN", write(C + "queries/extra.sql", "SELECT 1 FROM app.events WHERE tenant_id = {tenant:UInt32}\n")),
 ("plan gate loses its negative check", "EXPLAIN", sub(C + "gates/plan_check.py", "must_fail", "mustnot")),
 ("negative case removed", "EXPLAIN", rename(C + "gates/negative/unindexed_amount.json", C + "gates/negative/unindexed_amount.txt")),
 ("live script stops reading system.grants", "LIVE", sub("scripts/clickhouse-live.sh", "system.grants", "system.grantz", True)),
 ("live script prunes the world", "LIVE", append("scripts/clickhouse-live.sh", "docker system prune -f")),
 ("DSN skips verification", "CLIENT", sub(C + "CLIENT.md", "skip_verify=false", "skip_verify=true")),
 ("DSN without a read timeout", "CLIENT", sub(C + "CLIENT.md", "&read_timeout=30s", "")),
 ("alert uses an unknown metric", "METRICS", sub(C + "observability/alerts/clickhouse.rules.yml", "ClickHouseMetrics_ReadonlyReplica", "ClickHouseMetrics_Bogus")),
 ("required metric no alert uses", "METRICS", append(C + "observability/required-metrics.txt", "ClickHouseMetrics_Orphan   # nobody reads me")),
 ("prometheus scrape without TLS CA", "METRICS", sub(C + "observability/prometheus.yml", "ca_file: /run/secrets/ch_ca", "insecure_skip_verify: true")),
 ("alert without its tests", "ALERT-TEST", sub(C + "observability/alerts/clickhouse.rules.test.yml", "alertname: ClickHouseDiskLow", "alertname: ClickHouseDiskLowX", True)),
 ("alert case with exp_alerts omitted", "ALERT-TEST", sub(C + "observability/alerts/clickhouse.rules.test.yml", "        exp_alerts: []\n", "        exp_alerts: []\n      - eval_time: 1m\n        alertname: ClickHouseDown\n")),
 ("alert case with exp_alerts bare", "ALERT-TEST", sub(C + "observability/alerts/clickhouse.rules.test.yml", "        exp_alerts: []\n", "        exp_alerts: []\n      - eval_time: 1m\n        alertname: ClickHouseDown\n        exp_alerts:\n")),
 ("alert case with exp_alerts null", "ALERT-TEST", sub(C + "observability/alerts/clickhouse.rules.test.yml", "        exp_alerts: []\n", "        exp_alerts: []\n      - eval_time: 1m\n        alertname: ClickHouseDown\n        exp_alerts: null\n")),
 ("alert case with exp_alerts tilde", "ALERT-TEST", sub(C + "observability/alerts/clickhouse.rules.test.yml", "        exp_alerts: []\n", "        exp_alerts: []\n      - eval_time: 1m\n        alertname: ClickHouseDown\n        exp_alerts: ~\n")),
 ("alert without a runbook annotation", "ALERT-TEST", sub(C + "observability/alerts/clickhouse.rules.yml", '          runbook: "clickhouse/observability/RUNBOOK.md#clickhousedown"\n', "")),
 ("runbook anchor broken", "RUNBOOK", sub(C + "observability/RUNBOOK.md", "## clickhousedisklow", "## disk")),
 ("README loses the licence", "RUNBOOK", sub(C + "README.md", "Apache-2.0", "open source", True)),
 ("manifest id changed", "MODULE-JSON", sub("module.json", '"id": "db-clickhouse"', '"id": "db-other"')),
 ("repo.yaml without this unit", "REPO-YAML", write("repo.yaml", "units:\n  - { id: \"x\", kind: \"database\", language: \"mysql\", path: \"x\" }\n")),
]
# ---- ONE classifier, two entry points: every PARITY statement must be refused by the check AND by the runner (migrate.sh, before it
# connects); every ACCEPT statement by neither. The runner is run for real (no server needed: the refusal comes first).
M5, M5D = C + "migrations/0005_x.sql", C + "migrations/0005_x_destructive.sql"
def mv_copy(name, to, frm_extra=""):
    def f(root):
        t = open(os.path.join(root, C + "migrations/0003_events_hourly_mv.sql")).read() if os.path.exists(os.path.join(root, C + "migrations/0003_events_hourly_mv.sql")) else None
        if t is None:
            import glob; t = open(glob.glob(os.path.join(root, C + "migrations/0003*.sql"))[0]).read()
        open(os.path.join(root, M5), "w").write(t.replace("events_hourly_mv", name).replace("TO app.events_hourly", "TO app." + to))
    return f
PARITY = [
 ("parity: MODIFY TTL on its own line", "MIGRATION", write(M5, "ALTER TABLE app.events\n MODIFY TTL event_time + INTERVAL 1 DAY;\n")),
 ("parity: DELETE WHERE after a line break", "MIGRATION", write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String,\n DELETE WHERE 1;\n")),
 ("parity: UPDATE on its own line", "MIGRATION", write(M5, "ALTER TABLE app.events\nUPDATE amount = 0 WHERE 1;\n")),
 ("parity: ON CLUSTER", "MIGRATION", write(M5, "ALTER TABLE app.events ON CLUSTER c ADD COLUMN IF NOT EXISTS z String;\n")),
 ("parity: CREATE OR REPLACE TABLE over events", "MIGRATION", write(M5, "CREATE OR REPLACE TABLE app.events (x UInt8) ENGINE = MergeTree ORDER BY x;\n")),
 ("parity: CREATE FUNCTION", "MIGRATION", write(M5, "CREATE FUNCTION f AS (x) -> x + 1;\n")),
 ("parity: CTAS with ENGINE Memory", "SCHEMA", write(M5, "CREATE TABLE app.t9 ENGINE = Memory AS SELECT 1;\n")),
 ("parity: guard names another table than the one altered", "MIGRATION", write(M5D, "-- guard: app.events_hourly\nALTER TABLE app.events MODIFY TTL event_time + INTERVAL 99 DAY;\n")),
 ("parity: guarded destructive plus an extra DELETE", "MIGRATION", write(M5D, "-- guard: app.events\nALTER TABLE app.events MODIFY TTL event_time + INTERVAL 99 DAY, DELETE WHERE 1;\n")),
 ("parity: guarded destructive plus an extra UPDATE", "MIGRATION", write(M5D, "-- guard: app.events\nALTER TABLE app.events MODIFY TTL event_time + INTERVAL 99 DAY,\n UPDATE amount = 0 WHERE 1;\n")),
 ("parity: guarded destructive plus DROP COLUMN", "MIGRATION", write(M5D, "-- guard: app.events\nALTER TABLE app.events MODIFY TTL event_time + INTERVAL 99 DAY, DROP COLUMN amount;\n")),
 ("parity: a second MV into the rollup (double count)", "SCHEMA", mv_copy("events_hourly_mv2", "events_hourly")),
 ("parity: an MV writing into its own source", "SCHEMA", write(M5, "CREATE MATERIALIZED VIEW IF NOT EXISTS app.loop_mv TO app.events AS SELECT tenant_id FROM app.events;\n")),
 ("parity: an MV into a table another MV reads", "SCHEMA", write(M5, "CREATE MATERIALIZED VIEW IF NOT EXISTS app.chain_mv TO app.events AS SELECT tenant_id FROM app.events_hourly;\n")),
 ("parity: DEFAULT subquery over a table function split across lines", "SCHEMA", write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z UInt64 DEFAULT (SELECT count() FROM url\n('http://x.invalid/a', 'CSV'));\n")),
 ("parity: DEFAULT dictGet", "SCHEMA", write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z UInt64 DEFAULT dictGet('d', 'a', toUInt64(1));\n")),
 ("parity: MATERIALIZED subquery", "SCHEMA", write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z UInt64 MATERIALIZED (SELECT 1);\n")),
 ("parity: DEFAULT call split from its parenthesis", "SCHEMA", write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String DEFAULT file\n('/etc/passwd', 'RawBLOB');\n")),
 ('parity: a heredoc quote hides a second statement (DROP)', 'MIGRATION', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String COMMENT $$'$$; DROP TABLE app.events; ALTER TABLE app.events COMMENT COLUMN x $$'$$;\n")),
 ('parity: a CREATE TABLE with nothing after the name (the classifier cannot parse it)', 'MIGRATION', write(M5, "CREATE TABLE app.x;\n")),
 ('parity: a // comment hides a DROP from a client that stops at the first error', 'MIGRATION', write(M5, "ALTER TABLE app.events COMMENT COLUMN user_id 'x'; // ; DROP TABLE app.events;\n")),
 ('parity: a // comment before CREATE', 'MIGRATION', write(M5, '// x\nCREATE TABLE IF NOT EXISTS app.events (tenant_id UInt64);\n')),
 ('parity: a # comment', 'MIGRATION', write(M5, '# x\nALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String;\n')),
 ('parity: a #! comment', 'MIGRATION', write(M5, '#!x\nALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String;\n')),
 ("parity: a hex-escaped quoted system database in a projection", "MIGRATION", write(M5, "ALTER TABLE app.events ADD PROJECTION IF NOT EXISTS p9 (SELECT \"sy\\x73tem\".\"tables\".\"name\" ORDER BY tenant_id);\n")),
 ("parity: a hex-escaped backtick system database in a DEFAULT", "MIGRATION", write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String DEFAULT `sy\\x73tem`.`tables`.`name`;\n")),
 ("parity: a hex-escaped quoted system database as a view source", "MIGRATION", write(C + "migrations/0003_events_hourly_mv.sql", "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO app.events_hourly AS SELECT tenant_id FROM \"sy\\x73tem\".\"numbers\";\n")),
 ("parity: a hex-escaped function name", "MIGRATION", write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String DEFAULT \"fi\\x6ce\"('/etc/passwd');\n")),
 ("parity: a qualified name in a projection body", "SCHEMA", write(M5, "ALTER TABLE app.events ADD PROJECTION IF NOT EXISTS p9 (SELECT otherdb.t.x ORDER BY tenant_id);\n")),
 ("parity: an unqualified view source", "SCHEMA", write(C + "migrations/0003_events_hourly_mv.sql", "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO app.events_hourly AS SELECT tenant_id FROM events;\n")),
 ("parity: an unqualified view target", "SCHEMA", write(C + "migrations/0003_events_hourly_mv.sql", "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO events_hourly AS SELECT tenant_id FROM app.events;\n")),
 ("parity: a view target in another database", "SCHEMA", write(C + "migrations/0003_events_hourly_mv.sql", "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO otherdb.t AS SELECT tenant_id FROM app.events;\n")),
 ("parity: a view source in another database", "SCHEMA", write(C + "migrations/0003_events_hourly_mv.sql", "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO app.events_hourly AS SELECT tenant_id FROM otherdb.t;\n")),
 ("parity: an unqualified ALTER target", "MIGRATION", write(M5, "ALTER TABLE events ADD COLUMN IF NOT EXISTS z String;\n")),
 ('parity: a lone # is not a comment', 'MIGRATION', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String #x\n;\n")),
 ('parity: unterminated string literal', 'MIGRATION', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String COMMENT 'abc;\n")),
 ('parity: unterminated block comment', 'MIGRATION', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String /* abc;\n")),
 ('parity: no-break space between keywords', 'MIGRATION', write(M5, "ALTER\u00a0TABLE app.events ADD COLUMN IF NOT EXISTS z String;\n")),
 ('parity: a byte order mark', 'MIGRATION', write(M5, "\ufeffALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String;\n")),
 ('parity: ALTER with no action', 'MIGRATION', write(M5, "ALTER TABLE app.events;\n")),
 ('parity: ALTER with a trailing comma', 'MIGRATION', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String,;\n")),
 ('parity: a one-word statement', 'MIGRATION', write(M5, "ALTER;\n")),
 ('parity: ALTER ADD COLUMN with a column TTL', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String TTL event_time + INTERVAL 1 SECOND;\n")),
 ('parity: CREATE TABLE column with a column TTL', 'SCHEMA', write(M5, "CREATE TABLE IF NOT EXISTS app.events (tenant_id UInt64, event_type String, event_time DateTime, z String TTL event_time + INTERVAL 1 SECOND) ENGINE = MergeTree PARTITION BY toYYYYMM(event_time) ORDER BY (tenant_id, event_type, event_time) TTL event_time + INTERVAL 13 MONTH DELETE;\n")),
 ('parity: CREATE TABLE column EPHEMERAL', 'SCHEMA', write(M5, "CREATE TABLE IF NOT EXISTS app.events (tenant_id UInt64, event_type String, event_time DateTime, z String EPHEMERAL) ENGINE = MergeTree PARTITION BY toYYYYMM(event_time) ORDER BY (tenant_id, event_type, event_time) TTL event_time + INTERVAL 13 MONTH DELETE;\n")),
 ('parity: ALTER-added DOUBLE money column', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS total_price DOUBLE;\n")),
 ('parity: ALTER-added column of a type outside the allowlist', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z JSON;\n")),
 ('parity: ALTER with per-query SETTINGS', 'MIGRATION', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String SETTINGS mutations_sync = 2;\n")),
 ('parity: ALTER ADD INDEX with a type outside the allowlist', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD INDEX IF NOT EXISTS i9 user_id TYPE hypothesis GRANULARITY 1;\n")),
 ('parity: CREATE TABLE ON CLUSTER', 'MIGRATION', write(M5, "CREATE TABLE IF NOT EXISTS app.events ON CLUSTER c (tenant_id UInt64, event_type String, event_time DateTime, z String) ENGINE = MergeTree PARTITION BY toYYYYMM(event_time) ORDER BY (tenant_id, event_type, event_time) TTL event_time + INTERVAL 13 MONTH DELETE;\n")),
 ('parity: MV with a comma join', 'SCHEMA', write(C + "migrations/0003_events_hourly_mv.sql", "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO app.events_hourly AS SELECT tenant_id, event_type, toStartOfHour(event_time) AS hour, count() AS events FROM app.events, otherdb.t;\n")),
 ('parity: MV with SETTINGS', 'SCHEMA', write(C + "migrations/0003_events_hourly_mv.sql", "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO app.events_hourly AS SELECT tenant_id, event_type, toStartOfHour(event_time) AS hour, count() AS events FROM app.events GROUP BY tenant_id, event_type, hour SETTINGS max_threads = 1;\n")),
 ('parity: MV with INTO OUTFILE', 'SCHEMA', write(C + "migrations/0003_events_hourly_mv.sql", "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO app.events_hourly AS SELECT tenant_id, event_type, toStartOfHour(event_time) AS hour, count() AS events FROM app.events INTO OUTFILE 'x';\n")),
 ('parity: a CR ends the comment for the policy but not for the server (TRUNCATE hidden)', 'MIGRATION', write(M5, "-- a\rALTER TABLE app.events COMMENT COLUMN user_id 'x\nTRUNCATE TABLE app.events; --';\n")),
 ('parity: a CRLF line ending', 'MIGRATION', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String;\r\n")),
 ('parity: a double-quoted function name (dictGet)', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String DEFAULT \"dictGet\"('d','a',toUInt64(1));\n")),
 ('parity: a double-quoted function name (file)', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String DEFAULT \"file\"('/etc/passwd');\n")),
 ('parity: a double-quoted function name (url)', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String DEFAULT \"url\"('http://x.invalid/a', 'CSV');\n")),
 ('parity: a double-quoted system.tables name in a DEFAULT', 'MIGRATION', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String DEFAULT \"system\".\"tables\".\"name\";\n")),
 ('parity: a double-quoted function in a projection', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD PROJECTION IF NOT EXISTS p9 (SELECT \"file\"('/etc/passwd') ORDER BY tenant_id);\n")),
 ('parity: a double-quoted other database', 'MIGRATION', write(M5, "ALTER TABLE \"app_meta\".\"schema_migrations\" ADD COLUMN IF NOT EXISTS z String;\n")),
 ('parity: a double-quoted index type', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD INDEX IF NOT EXISTS i9 user_id TYPE \"hypothesis\" GRANULARITY 1;\n")),
 ('parity: a double-quoted money column type', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS \"total_price\" Float64;\n")),
 ('parity: an MV reading a double-quoted system table', 'MIGRATION', write(C + "migrations/0003_events_hourly_mv.sql", "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO app.events_hourly AS SELECT tenant_id FROM \"system\".\"numbers\";\n")),
 ('parity: an MV with a double-quoted function in its body', 'SCHEMA', write(C + "migrations/0003_events_hourly_mv.sql", "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO app.events_hourly AS SELECT \"file\"('x') FROM app.events;\n")),
 ('parity: a $tag$ after a bare word (heredoc swallows a DROP)', 'MIGRATION', write(M5, "ALTER TABLE app.events COMMENT COLUMN user_id$b$ 'c' $b$; DROP TABLE app.events; $b$;\n")),
 ('parity: garbage after the column type', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z UInt8 garbage here;\n")),
 ('parity: DEFAULT with IN over a table', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z UInt8 DEFAULT 1 IN app.events;\n")),
 ('parity: a column expression with a dotted name', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z UInt8 DEFAULT app.events.x;\n")),
 ('parity: COMMENT COLUMN with a tail', 'MIGRATION', write(M5, "ALTER TABLE app.events COMMENT COLUMN user_id 'c' garbage;\n")),
 ('parity: MATERIALIZE INDEX with a tail', 'MIGRATION', write(M5, "ALTER TABLE app.events MATERIALIZE INDEX i1 junk;\n")),
 ('parity: ADD INDEX with a tail after GRANULARITY', 'SCHEMA', write(M5, "ALTER TABLE app.events ADD INDEX IF NOT EXISTS i9 user_id TYPE minmax GRANULARITY 1 junk;\n")),
 ('parity: ADD PROJECTION with a tail after the body', 'MIGRATION', write(M5, "ALTER TABLE app.events ADD PROJECTION IF NOT EXISTS p9 (SELECT tenant_id ORDER BY tenant_id) junk;\n")),
 ("parity ACCEPT: '//' and '#' inside a string", 'ACCEPT', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String COMMENT '// # x';\n")),
 ('parity ACCEPT: // and # inside a block comment', 'ACCEPT', write(M5, 'ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String /* // # */;\n')),
 ('parity ACCEPT: double-quoted app names', 'ACCEPT', write(M5, "ALTER TABLE \"app\".\"events\" ADD COLUMN IF NOT EXISTS z String;\n")),
 ('parity ACCEPT: every column clause in order', 'ACCEPT', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z LowCardinality(String) DEFAULT '' COMMENT 'x' CODEC(ZSTD(1)) AFTER user_id;\n")),
 ('parity ACCEPT: an index with args and AFTER', 'ACCEPT', write(M5, "ALTER TABLE app.events ADD INDEX IF NOT EXISTS i9 user_id TYPE bloom_filter(0.01) GRANULARITY 4 AFTER user_id;\n")),
 ('parity ACCEPT: a nested block comment', 'ACCEPT', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String /* a /* b */ DROP TABLE x; */;\n")),
 ('parity ACCEPT: a heredoc COMMENT', 'ACCEPT', write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String COMMENT $$it's; fine$$;\n")),
 ("parity ACCEPT: a plain ADD COLUMN", "ACCEPT", write(M5, "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS note String;\n")),
 ("parity ACCEPT: a guarded destructive file for its own table", "ACCEPT", write(M5D, "-- guard: app.events\nALTER TABLE app.events MODIFY TTL event_time + INTERVAL 99 DAY;\n")),
]
MUT += PARITY
MUT += [
 ("the policy service gets a network", "HARDENING", sub(CO, 'network_mode: "none"', 'network_mode: "service:clickhouse"')),
 ("the policy service writes the verdict somewhere else", "HARDENING", sub(CO, "/var/tmp/verdict", "/tmp/verdict")),
 ("the policy service reads another directory", "HARDENING", sub(CO, '"/migrations", "/var/tmp/verdict"', '"/migrations-x", "/var/tmp/verdict"')),
 ("the runner mounts the verdict volume read-write", "HARDENING", sub(CO, "policy_verdict:/verdict:ro", "policy_verdict:/verdict")),
 ("the backup job mounts the verdict volume read-write", "HARDENING", sub(CO, "      - ./bootstrap:/bootstrap:ro\n    secrets: [ch_ca, ch_backup_password]", "      - ./bootstrap:/bootstrap:ro\n      - policy_verdict:/verdict\n    secrets: [ch_ca, ch_backup_password]")),
 ("the runner no longer waits for the policy service", "HARDENING", sub(CO, "      policy:\n        condition: service_completed_successfully\n", "")),
 ("the runner waits for the policy service only until it started", "HARDENING", sub(CO, "condition: service_completed_successfully", "condition: service_started")),
 ("the policy image differs from image.lock", "IMAGE-PIN", sub(CO, "sha256:44cf1793efa7", "sha256:aaaaaaaaaaaa")),
 ("image.lock loses the policy digest", "IMAGE-PIN", sub(C + "image.lock", "policy.digest = sha256:44cf", "policy.digest = sha256:xx")),
 ("the policy service gets a secret", "SECRETS", sub(CO, "      - policy_verdict:/var/tmp\n", "      - policy_verdict:/var/tmp\n    secrets: [ch_ca]\n")),
 ("no pids_limit on the policy service", "HARDENING", sub(CO, "    pids_limit: 50\n", "")),
 ("the verdict volume gets driver options", "HARDENING", sub(CO, "  policy_verdict: {}", "  policy_verdict: {driver: local}")),
 ("the receipt variable returns in the compose file", "MIGRATION", sub(CO, "      MIGRATIONS_DIR: /migrations\n", "      MIGRATIONS_DIR: /migrations\n      MIGRATE_POLICY_RECEIPT: ${MIGRATE_POLICY_RECEIPT:-}\n")),
 ("migrate.sh honours the receipt mode again", "MIGRATION", append(C + "bootstrap/migrate.sh", "# MIGRATE_POLICY_MODE=receipt")),
 ("a client session opens before the verdict is read", "MIGRATION", sub(C + "bootstrap/migrate.sh", 'policy_verdict_check "$M"', 'mk_cnf "$CNF_M" app_migrator "$secrets/ch_migrator_password" tcp\npolicy_verdict_check "$M"')),
 ("the runner sends the mounted file, not its private copy", "MIGRATION", sub(C + "bootstrap/migrate.sh", 'files+=("$priv/$b")', 'files+=("$M/$b")')),
 ("the runner drops its verdict refusal text", "MIGRATION", sub(C + "bootstrap/lib.sh", "does not list exactly the migration files present", "does not match", True)),
 ("init.sh sends something to the database before the verdict is checked", "MIGRATION", sub(C + "bootstrap/init.sh", 'policy_verdict_check "${MIGRATIONS_DIR', 'clickhouse-client -q "SELECT 1"\npolicy_verdict_check "${MIGRATIONS_DIR')),
 ("init.sh loses the verdict check", "MIGRATION", sub(C + "bootstrap/init.sh", 'policy_verdict_check "${MIGRATIONS_DIR:-/migrations}" "$verdict" "$boot"\n', "")),
 ("lib.sh drops the statements=1 shape", "MIGRATION", sub(C + "bootstrap/lib.sh", "statements=1", "statements=x", True)),
 ("the runner loses its verdict path", "MIGRATION", sub(C + "bootstrap/migrate.sh", "verdict=/verdict/verdict", "verdict=/nowhere/verdict")),
]
M1S = C + "migrations/0001_events.sql"
MUT += [
 ("SETTINGS on events: storage_policy (valid ORDER BY)", "SCHEMA", sub(M1S, "SETTINGS ttl_only_drop_parts = 1, index_granularity = 8192;", "SETTINGS ttl_only_drop_parts = 1, index_granularity = 8192, storage_policy = 'cold';")),
 ("SETTINGS on events: allow_nullable_key", "SCHEMA", sub(M1S, "SETTINGS ttl_only_drop_parts = 1, index_granularity = 8192;", "SETTINGS ttl_only_drop_parts = 1, allow_nullable_key = 1;")),
 ("SETTINGS on events: ttl_only_drop_parts not a number", "SCHEMA", sub(M1S, "ttl_only_drop_parts = 1, index_granularity", "ttl_only_drop_parts = 'x', index_granularity")),
 ("SETTINGS on events: disk", "SCHEMA", sub(M1S, "SETTINGS ttl_only_drop_parts = 1, index_granularity = 8192;", "SETTINGS disk = 's3_main';")),
]
roots = []
ok = bad = 0
DUMP = os.environ.get("SELFTEST_DUMP") == "1"
MSG = {}
#MSGBEGIN
MSG = {
 'image digest differs from image.lock': "compose.yml service clickhouse: image 'clickhouse/clickhouse-server:26",
 'image.lock tag latest': 'image.lock: clickhouse needs image, a non-latest tag and a sha256 dige',
 'image.lock stale': 'image.lock verified_utc is',
 'cap_drop emptied': 'compose.yml service clickhouse: cap_drop is required',
 'read_only false': 'compose.yml service clickhouse: read_only is required',
 'root user': 'compose.yml service clickhouse: user must be a non-root uid:gid (gid n',
 'privileged key': "compose.yml service clickhouse: key 'privileged' is not on the allowli",
 'network_mode host': 'compose.yml service bootstrap: network_mode may only be service:clickh',
 'no pids_limit': 'compose.yml service bootstrap: pids_limit is required',
 'extra volume mount': "compose.yml service bootstrap: volumes must be exactly ['./bootstrap:/",
 'conf mounted writable': "compose.yml service clickhouse: volumes must be exactly ['ch-data:/var",
 'healthcheck without TLS verification': 'healthcheck.sh must run SELECT 1 over verified TLS on 9440 (verificati',
 'restart policy': 'compose.yml service bootstrap: restart must be "no" or absent',
 'plaintext-ish port published to all interfaces': "compose.yml service clickhouse: ports must be exactly ['127.0.0.1:${CL",
 'flow-style ports with a plaintext port': "compose.yml service clickhouse: ports must be exactly ['127.0.0.1:${CL",
 'password in environment': 'compose.yml service clickhouse: environment variable CLICKHOUSE_PASSWO',
 'password assignment in a script': 'bootstrap/dc.sh carries a password assignment',
 'credentialed URL in the client doc': 'CLIENT.md carries a credentialed URL',
 'literal password in XML': 'conf/users.d/10-users.xml carries a literal <password>',
 'secret declared with a different path': 'compose.yml: secret ch_ca must be exactly {file: ${CLICKHOUSE_SECRETS_',
 'plaintext tcp_port back': 'config.d/10-hardening.xml: /tcp_port must be exactly <tcp_port remove=',
 'http_port back': 'config.d/10-hardening.xml: /http_port must be exactly <http_port remov',
 'mysql_port not removed': 'config.d/10-hardening.xml: /mysql_port must be removed (<mysql_port re',
 'duplicate key (last wins)': 'config.d/10-hardening.xml: duplicate element /max_connections (the ser',
 'allow_no_password on': "config.d/10-hardening.xml: /allow_no_password is '1', must be '0'",
 'unknown element': 'config.d/10-hardening.xml: element /custom_x is not on the allowlist',
 'key under the wrong section': 'config.d/10-hardening.xml: required element /merge_tree/parts_to_throw',
 'setting changed in config only': "config.d/10-hardening.xml: /merge_tree/parts_to_throw_insert is '30000",
 'settings.table edited': 'conf/settings.table differs from the pinned checksum: update the check',
 'default account kept with an empty password': 'users.d/10-users.xml: /users/default must be exactly <default remove="',
 'admin reachable from anywhere': "users.d/10-users.xml: /users/ch_admin/networks/ip is '::/0', must be '",
 'admin network list widened (second ip)': "users.d/10-users.xml: /users/ch_admin/networks/ip is '0.0.0.0/0', must",
 'access_management for a second account': 'users.d/10-users.xml: element /users/other/access_management is not on',
 'ill-formed XML': 'config.d/10-hardening.xml is not well-formed XML: junk after document',
 'TLS 1.1 allowed': "config.d/10-hardening.xml: /openSSL/server/disableProtocols is 'sslv2,",
 'client verification none': 'mk_cnf must verify the server strictly against /run/secrets/ch_ca',
 'client accepts any certificate': 'backup.sh: client TLS/login options belong in mk_cnf: clickhouse-clien',
 'client without a config file': 'backup.sh: clickhouse-client without --config-file (only mk_cnf may ca',
 'tls-init CA lives ten years': 'tls-init.sh must write 0400 files with umask 077 and a short-lived (30',
 'mk_cnf accepts another mode': 'mk_cnf must refuse every mode but tcp (an unverified or plaintext logi',
 'mk_cnf output world-readable': 'mk_cnf output must be mode 0600',
 'read-only role widened to *.*': 'global grant to r_app_ro: GRANT SELECT ON * . * TO R_APP_RO',
 'GRANT ALL for the writer': 'no GRANT OPTION and no ALL: GRANT ALL ON APP . * TO R_APP_RW',
 'lowercase quoted grant option': '10-roles.sql: statement shape is not on the allowlist: GRANT SELECT ON',
 'writer may drop tables': "r_app_rw grants must be exactly {'app.*': ['INSERT', 'SELECT']}, got {",
 'ledger account may drop the ledger (same privilege union)': "r_ledger grants must be exactly {'app_meta.schema_migrations': ['INSER",
 'migrator may touch the ledger database': "r_migrator grants must be exactly {'app.*': ['ALTER ADD COLUMN', 'ALTE",
 'monitor reads application data': "r_monitor grants must be exactly {'system.metrics': ['SELECT'], 'syste",
 'plaintext password for an account': 'account statement outside the allowlist (sha256_hash from its own {pw_',
 'account without password': 'account statement outside the allowlist (sha256_hash from its own {pw_',
 'profile applied to ALL': 'profile app_ro_p must apply TO app_ro only',
 'CONST dropped from the read-only profile': 'profile app_ro_p must hold exactly the settings and constraints of set',
 'backdoor account appended': 'account statement outside the allowlist (sha256_hash from its own {pw_',
 'privilege SQL in a shell file': 'backup.sh: privilege SQL belongs in bootstrap/10-roles.sql',
 'compose override file': 'compose.override.yml is not an expected file of this unit (compose mer',
 'extra XML the server would read': 'conf/users.d/99-extra.xml is not an expected file of this unit (compos',
 'unlisted .env file': '.env is not an expected file of this unit (compose merges override/.en',
 'symlink in the unit': 'conf/link.xml is a symlink',
 'rogue script placed by scripts/**': 'scripts/rogue.sh is placed by module.json (scripts/**) but is not on t',
 'bare docker compose in a script': 'clickhouse/bootstrap/sql.sh: `compose` as an argument of a command out',
 'dc drops --env-file': 'lib.sh dc must run docker compose with explicit -f files, --env-file /',
 'dc keeps COMPOSE_* from the caller': 'lib.sh dc must run docker compose with explicit -f files, --env-file /',
 'migration gap': '0004_events_add_country.sql: names must be NNNN_snake_case.sql, contig',
 'two statements in one migration': '0004_events_add_country.sql: exactly ONE statement per file (DDL is no',
 'GRANT in a migration': "0004_events_add_country.sql: forbidden word(s) ['GRANT'] (no grants, d",
 'DROP in a migration': "0004_events_add_country.sql: forbidden word(s) ['DROP'] (no grants, dr",
 'mutation in a migration': '0004_events_add_country.sql: ALTER action DELETE WHERE is not on the a',
 'migration touches the ledger': '0004_events_add_country.sql: a migration may not name app_meta, system',
 'migration in another database': '0004_events_add_country.sql: the object must be named app.<name> (no d',
 'CREATE DATABASE in a migration': "0004_events_add_country.sql: forbidden word(s) ['DATABASE'] (no grants",
 'runner loses its lock': "migrate.sh must keep 'migration_lock' (a refusal, the lock, the dirty",
 'runner loses the dirty state': "migrate.sh must keep 'DIRTY' (a refusal, the lock, the dirty state or",
 'runner stops reading stdin from /dev/null': "migrate.sh must keep '</dev/null' (a refusal, the lock, the dirty stat",
 'fact table without TTL': '0001_events.sql: a MergeTree table needs a TTL ... DELETE (no TTL = un',
 'day-level partitions': '0001_events.sql: PARTITION BY must be exactly toYYYYMM(<a Date/DateTim',
 'float money column': '0001_events.sql: money-like column amount must be Decimal, not Float64',
 'ALTER-added float money column': '0004_events_add_country.sql: money-like column total_price must be Dec',
 'ORDER BY tuple()': '0001_events.sql: ORDER BY must be a non-empty list of plain columns (t',
 'materialized view without TO': '0003_events_hourly_mv.sql: a materialized view must read TO app.<table',
 'projection removed': 'the module must keep one projection (the by_user path)',
 'skip index removed': 'the module must keep one skip index (bloom_filter)',
 'engine outside the allowlist': "0002_events_hourly.sql: ENGINE must be one of ['AGGREGATINGMERGETREE',",
 'MODIFY TTL in a normal migration (the 600000-rows-to-0 bypass)': '0004_events_add_country.sql: ALTER action MODIFY TTL is not on the all',
 'REMOVE TTL': '0004_events_add_country.sql: ALTER action REMOVE TTL is not on the all',
 'CLEAR COLUMN': '0004_events_add_country.sql: ALTER action CLEAR COLUMN is not on the a',
 'REPLACE PARTITION': '0004_events_add_country.sql: ALTER action REPLACE PARTITION is not on',
 'MOVE PARTITION': '0004_events_add_country.sql: ALTER action MOVE PARTITION is not on the',
 'DROP PARTITION': "0004_events_add_country.sql: forbidden word(s) ['DROP'] (no grants, dr",
 'DETACH PARTITION': "0004_events_add_country.sql: forbidden word(s) ['DETACH'] (no grants,",
 'MODIFY COLUMN': '0004_events_add_country.sql: ALTER action MODIFY COLUMN is not on the',
 'second action smuggled after an allowed one': '0004_events_add_country.sql: ALTER action MODIFY TTL is not on the all',
 'materialized view with DEFINER and SQL SECURITY': '0003_events_hourly_mv.sql: a migration may not name app_meta, system,',
 'materialized view reading a table function': '0003_events_hourly_mv.sql: url(...) is not an allowlisted pure functio',
 'materialized view reading a subquery': '0003_events_hourly_mv.sql: a SELECT is allowed only as the body of a m',
 'CREATE TABLE AS table function': '0004_events_add_country.sql: s3(...) is not an allowlisted pure functi',
 'table SETTINGS storage_policy': "0002_events_hourly.sql: table SETTINGS may only set ['index_granularit",
 'table SETTINGS disk = disk(...)': '0002_events_hourly.sql: disk(...) is not an allowlisted pure function ',
 'destructive file without a guard line': "0005_x_destructive.sql: a destructive migration needs a '-- guard: app",
 'destructive file that is not an ALTER action of the list': '0005_x_destructive.sql: ALTER action ADD COLUMN is not on the destruct',
 'runner loses its default refusal of destructive files': "migrate.sh must keep 'refused by default' (a refusal, the lock, the di",
 'migrator regains ALTER TTL': "r_migrator grants must be exactly {'app.*': ['ALTER ADD COLUMN', 'ALTE",
 'PARTITION BY a high-cardinality column': '0001_events.sql: PARTITION BY must be exactly toYYYYMM(<a Date/DateTim',
 'PARTITION BY a tuple with a user column': '0001_events.sql: PARTITION BY must be exactly toYYYYMM(<a Date/DateTim',
 'PARTITION BY toStartOfInterval one day': '0001_events.sql: toStartOfInterval(...) is not an allowlisted pure fun',
 'TTL of one second': '0001_events.sql: TTL must be <time column> + INTERVAL n DAY|WEEK|MONTH',
 'TTL moving data to another disk': '0001_events.sql: TTL must be <time column> + INTERVAL n DAY|WEEK|MONTH',
 'TTL shorter than the minimum retention': '0001_events.sql: TTL EVENT_TIME+INTERVAL1DAYDELETE is shorter than the',
 'PRIMARY KEY tuple()': '0001_events.sql: PRIMARY KEY must be absent or a non-empty prefix of O',
 'ORDER BY leading columns changed': '0001_events.sql: ORDER BY leading columns must match the declared expe',
 'ORDER BY a function of a column': '0001_events.sql: ORDER BY must be a non-empty list of plain columns (t',
 'constraint MAX removed from a profile': 'profile app_rw_p must hold exactly the settings and constraints of set',
 'extra setting in a profile': 'profile monitor_p must hold exactly the settings and constraints of se',
 'CHANGEABLE_IN_READONLY on the read-only profile': 'profile app_ro_p must hold exactly the settings and constraints of set',
 'quota deleted': 'quotas must equal settings.table exactly (a quota may not be missing,',
 'quota limit raised': 'quotas must equal settings.table exactly (a quota may not be missing,',
 'expectation names a missing skip index': "events_by_session: skip index 'idx_nope' does not exist on events",
 'expectation names a missing projection': "events_by_user: projection 'by_nobody' does not exist on events",
 'keys are not an ORDER BY prefix': "events_by_tenant_type_range: keys ['event_type', 'tenant_id'] are not",
 'query without an expectation': "queries and expectations differ: ['extra']",
 'plan gate loses its negative check': "plan_check.py must keep 'must_fail'",
 'negative case removed': 'the gate needs a negative case it must flag',
 'live script stops reading system.grants': 'clickhouse-live.sh must read back / run system.grants',
 'live script prunes the world': 'the live script may only touch its own compose project',
 'DSN skips verification': 'the DSN must require verified TLS (secure=true, skip_verify=false)',
 'DSN without a read timeout': 'the DSN needs read_timeout > 0',
 'alert uses an unknown metric': 'ClickHouseTableReadonly uses ClickHouseMetrics_Bogus which is not in r',
 'required metric no alert uses': 'ClickHouseMetrics_Orphan is used by no alert and is not marked dashboa',
 'prometheus scrape without TLS CA': 'prometheus.yml must scrape the built-in endpoint and the backup handle',
 'alert without its tests': 'ClickHouseDiskLow has no test where it fires',
 'alert case with exp_alerts omitted': 'the alert_rule_test for ClickHouseDown has no exp_alerts value',
 'alert case with exp_alerts bare': 'the alert_rule_test for ClickHouseDown has no exp_alerts value',
 'alert case with exp_alerts null': 'the alert_rule_test for ClickHouseDown has no exp_alerts value',
 'alert case with exp_alerts tilde': 'the alert_rule_test for ClickHouseDown has no exp_alerts value',
 'alert without a runbook annotation': 'ClickHouseDown lacks the runbook annotation/label',
 'runbook anchor broken': 'ClickHouseDiskLow: runbook anchor is not a heading of RUNBOOK.md',
 'README loses the licence': 'README.md must document Apache-2.0',
 'manifest id changed': 'manifest differs from the db-clickhouse contract',
 'repo.yaml without this unit': 'repo.yaml has no unit database/database/clickhouse path clickhouse',
 'example secret holds a real-looking value': 'secrets/ch_app_ro_password.example must be ONLY a change-me placeholde',
 'parity: MODIFY TTL on its own line': "0005_x.sql: ALTER action MODIFY TTL is not on the allowlist ['ADD COLU",
 'parity: DELETE WHERE after a line break': "0005_x.sql: ALTER action DELETE WHERE is not on the allowlist ['ADD CO",
 'parity: UPDATE on its own line': "0005_x.sql: ALTER action UPDATE AMOUNT is not on the allowlist ['ADD C",
 'parity: ON CLUSTER': '0005_x.sql: P-CLUSTER: ON CLUSTER is refused (README: a single node; r',
 'parity: CREATE OR REPLACE TABLE over events': '0005_x.sql: only CREATE TABLE and CREATE MATERIALIZED VIEW are allowed',
 'parity: CREATE FUNCTION': '0005_x.sql: only CREATE TABLE and CREATE MATERIALIZED VIEW are allowed',
 'parity: CTAS with ENGINE Memory': '0005_x.sql: a SELECT is allowed only as the body of a materialized vie',
 'parity: guard names another table than the one altered': "0005_x_destructive.sql: a destructive migration needs a '-- guard: app",
 'parity: guarded destructive plus an extra DELETE': '0005_x_destructive.sql: a destructive migration holds exactly ONE acti',
 'parity: guarded destructive plus an extra UPDATE': '0005_x_destructive.sql: a destructive migration holds exactly ONE acti',
 'parity: guarded destructive plus DROP COLUMN': "0005_x_destructive.sql: forbidden word(s) ['DROP'] (no grants, drops,",
 'parity: a second MV into the rollup (double count)': '0003_events_hourly_mv.sql, 0005_x.sql: more than one materialized view',
 'parity: an MV writing into its own source': '0005_x.sql: a materialized view may not write into its own source app.',
 'parity: an MV into a table another MV reads': '0003_events_hourly_mv.sql: app.events_hourly is the source of another',
 'parity: DEFAULT subquery over a table function split across lines': '0005_x.sql: url(...) is not an allowlisted pure function (no table fun',
 'parity: DEFAULT dictGet': '0005_x.sql: dictGet(...) is not an allowlisted pure function (no table',
 'parity: MATERIALIZED subquery': '0005_x.sql: a SELECT is allowed only as the body of a materialized vie',
 'parity: DEFAULT call split from its parenthesis': '0005_x.sql: file(...) is not an allowlisted pure function (no table fu',
 'SETTINGS on events: storage_policy (valid ORDER BY)': "0001_events.sql: table SETTINGS may only set ['index_granularity', 'tt",
 'SETTINGS on events: allow_nullable_key': "0001_events.sql: table SETTINGS may only set ['index_granularity', 'tt",
 'SETTINGS on events: ttl_only_drop_parts not a number': "0001_events.sql: table SETTINGS may only set ['index_granularity', 'tt",
 'SETTINGS on events: disk': "0001_events.sql: table SETTINGS may only set ['index_granularity', 'tt",
 'parity: a heredoc quote hides a second statement (DROP)': '0005_x.sql: exactly ONE statement per file (DDL is not transactional: ',
 'parity: a CREATE TABLE with nothing after the name (the classifier cannot parse it)': 'P-INTERNAL: the classifier failed on this input (IndexError: list index o',
 'parity: a // comment hides a DROP from a client that stops at the first error': "0005_x.sql: P-LEX: '//' outside a literal is refused (the pinned lexer reads",
 'parity: a // comment before CREATE': "0005_x.sql: P-LEX: '//' outside a literal is refused (the pinned lexer reads",
 'parity: a # comment': "0005_x.sql: P-LEX: '#' outside a literal is refused (the server reads '",
 'parity: a #! comment': "0005_x.sql: P-LEX: '#' outside a literal is refused (the server reads '",
 'parity: a lone # is not a comment': "0005_x.sql: P-LEX: '#' outside a literal is refused (the server reads '",
 'parity: unterminated string literal': "0005_x.sql: P-LEX: an unterminated ' literal (the server refuses it)",
 'parity: unterminated block comment': '0005_x.sql: P-LEX: an unterminated /* comment (the server refuses it)',
 'parity: no-break space between keywords': '0005_x.sql: P-LEX: character U+00A0 outside printable ASCII outside a ',
 'parity: a byte order mark': '0005_x.sql: P-LEX: character U+FEFF outside printable ASCII outside a ',
 'parity: ALTER with no action': '0005_x.sql: P-ALTER-EMPTY: an ALTER needs at least one action and no e',
 'parity: ALTER with a trailing comma': '0005_x.sql: P-ALTER-EMPTY: an ALTER needs at least one action and no e',
 'parity: a one-word statement': '0005_x.sql: P-SHORT: a statement of 1 tokens is neither CREATE nor ALT',
 'parity: ALTER ADD COLUMN with a column TTL': "0005_x.sql: P-COLUMN-CLAUSE: column z uses ['TTL'] (a column TTL delet",
 'parity: CREATE TABLE column with a column TTL': "0005_x.sql: P-COLUMN-CLAUSE: column z uses ['TTL'] (a column TTL delet",
 'parity: CREATE TABLE column EPHEMERAL': "0005_x.sql: P-COLUMN-CLAUSE: column z uses ['EPHEMERAL'] (a column TTL",
 'parity: ALTER-added DOUBLE money column': '0005_x.sql: column total_price has a type outside the allowlist',
 'parity: ALTER-added column of a type outside the allowlist': '0005_x.sql: column z has a type outside the allowlist',
 'parity: ALTER with per-query SETTINGS': "0005_x.sql: P-TRAILING: ['SETTINGS'] inside an ALTER action (no per-qu",
 'parity: ALTER ADD INDEX with a type outside the allowlist': '0005_x.sql: skip index must be INDEX name expr TYPE {BLOOM_FILTER|MINM',
 'parity: CREATE TABLE ON CLUSTER': '0005_x.sql: P-CLUSTER: ON CLUSTER is refused (README: a single node; r',
 'parity: MV with a comma join': '0003_events_hourly_mv.sql: P-QUALIFIED: a dot outside the three allowe',
 'parity: MV with SETTINGS': "0003_events_hourly_mv.sql: P-MV-BODY: ['SETTINGS'] in a materialized v",
 'parity: MV with INTO OUTFILE': "0003_events_hourly_mv.sql: P-MV-BODY: ['INTO', 'OUTFILE'] in a materia",
 'parity: a CR ends the comment for the policy but not for the server (TRUNCATE hidden)': '0005_x.sql: P-LEX: a carriage return inside a line comment (the server',
 'parity: a CRLF line ending': '0005_x.sql: P-LEX: a carriage return outside a literal (the server end',
 'parity: a double-quoted function name (dictGet)': '0005_x.sql: dictGet(...) is not an allowlisted pure function (no table',
 'parity: a double-quoted function name (file)': '0005_x.sql: file(...) is not an allowlisted pure function (no table fu',
 'parity: a double-quoted function name (url)': '0005_x.sql: url(...) is not an allowlisted pure function (no table fun',
 'parity: a double-quoted system.tables name in a DEFAULT': '0005_x.sql: a migration may not name app_meta, system, DEFINER or SQL ',
 'parity: a double-quoted function in a projection': '0005_x.sql: file(...) is not an allowlisted pure function (no table fu',
 'parity: a double-quoted other database': '0005_x.sql: a migration may not name app_meta, system, DEFINER or SQL ',
 'parity: a double-quoted index type': '0005_x.sql: skip index must be INDEX name expr TYPE {BLOOM_FILTER|MINM',
 'parity: a double-quoted money column type': '0005_x.sql: money-like column "total_price" must be Decimal, not Float',
 'parity: an MV reading a double-quoted system table': '0003_events_hourly_mv.sql: a migration may not name app_meta, system, ',
 'parity: an MV with a double-quoted function in its body': '0003_events_hourly_mv.sql: file(...) is not an allowlisted pure functi',
 'parity: a $tag$ after a bare word (heredoc swallows a DROP)': '0005_x.sql: P-ACTION-TAIL: COMMENT COLUMN is not in the exact shape th',
 'parity: garbage after the column type': '0005_x.sql: P-COLUMN-TAIL: column z: garbage here after the type is no',
 'parity: DEFAULT with IN over a table': '0005_x.sql: P-QUALIFIED: a dot outside the three allowed positions (th',
 'parity: a column expression with a dotted name': '0005_x.sql: P-QUALIFIED: a dot outside the three allowed positions (th',
 'parity: COMMENT COLUMN with a tail': '0005_x.sql: P-ACTION-TAIL: COMMENT COLUMN is not in the exact shape th',
 'parity: MATERIALIZE INDEX with a tail': '0005_x.sql: P-ACTION-TAIL: MATERIALIZE INDEX is not in the exact shape',
 'parity: ADD INDEX with a tail after GRANULARITY': '0005_x.sql: P-INDEX-TAIL: an index is exactly name expr TYPE t[(args)]',
 'parity: ADD PROJECTION with a tail after the body': '0005_x.sql: P-ACTION-TAIL: ADD PROJECTION is not in the exact shape th',
 'parity: a hex-escaped quoted system database in a projection': '0005_x.sql: P-LEX: a backslash inside a quoted identifier is refused (',
 'parity: a hex-escaped backtick system database in a DEFAULT': '0005_x.sql: P-LEX: a backslash inside a quoted identifier is refused (',
 'parity: a hex-escaped quoted system database as a view source': '0003_events_hourly_mv.sql: P-LEX: a backslash inside a quoted identifi',
 'parity: a hex-escaped function name': '0005_x.sql: P-LEX: a backslash inside a quoted identifier is refused (',
 'parity: a qualified name in a projection body': '0005_x.sql: P-QUALIFIED: a dot outside the three allowed positions (th',
 'parity: an unqualified view source': '0003_events_hourly_mv.sql: a materialized view may only read FROM/JOIN',
 'parity: an unqualified view target': '0003_events_hourly_mv.sql: a materialized view must read TO app.<table',
 'parity: a view target in another database': '0003_events_hourly_mv.sql: a materialized view must read TO app.<table',
 'parity: a view source in another database': '0003_events_hourly_mv.sql: a materialized view may only read FROM/JOIN',
 'parity: an unqualified ALTER target': '0005_x.sql: the object must be named app.<name> (no default database, ',
 'the policy service gets a network': 'compose.yml service policy: the policy service must have network_mode ',
 'the policy service writes the verdict somewhere else': "compose.yml service policy: entrypoint ['python3', '-I', '-B', '/boots",
 'the policy service reads another directory': "compose.yml service policy: entrypoint ['python3', '-I', '-B', '/boots",
 'the runner mounts the verdict volume read-write': "compose.yml service bootstrap: volumes must be exactly ['./bootstrap:/",
 'the backup job mounts the verdict volume read-write': "compose.yml service backup: volumes must be exactly ['./bootstrap:/boo",
 'the runner no longer waits for the policy service': "compose.yml service bootstrap: depends_on must be exactly {'clickhouse",
 'the runner waits for the policy service only until it started': "compose.yml service bootstrap: depends_on must be exactly {'clickhouse",
 'the policy image differs from image.lock': "compose.yml service policy: image 'python:3.12-slim-bookworm@sha256:aa",
 'image.lock loses the policy digest': 'image.lock: policy needs image, a non-latest tag and a sha256 digest',
 'the policy service gets a secret': 'compose.yml service policy: the policy service holds no secret (it rea',
 'no pids_limit on the policy service': 'compose.yml service policy: pids_limit is required',
 'the verdict volume gets driver options': 'compose.yml: top-level volume policy_verdict must be {} (or the one do',
 'the receipt variable returns in the compose file': 'the receipt mechanism is gone (MIGRATE_POLICY_RECEIPT / MIGRATE_POLICY',
 'migrate.sh honours the receipt mode again': 'the receipt mechanism is gone (MIGRATE_POLICY_RECEIPT / MIGRATE_POLICY',
 'a client session opens before the verdict is read': 'migrate.sh must call policy_verdict_check before the first client conf',
 'the runner sends the mounted file, not its private copy': 'migrate.sh must hash, compare and send ONE private copy of each file (',
 'the runner drops its verdict refusal text': "lib.sh policy_verdict_check must keep 'does not list exactly the migra",
 'the runner loses its verdict path': "migrate.sh must keep 'verdict=/verdict/verdict' (a refusal, the lock, ",
 'init.sh sends something to the database before the verdict is checked': 'init.sh must call policy_verdict_check BEFORE anything is sent to the ',
 'init.sh loses the verdict check': 'init.sh must call policy_verdict_check BEFORE anything is sent to the ',
 'lib.sh drops the statements=1 shape': "lib.sh policy_verdict_check must keep 'statements=1' (the one verdict ",
}
#MSGEND
PRIS = os.path.join(T, "pristine"); os.makedirs(PRIS)   # one real copy on the scratch filesystem; every mutant is a tree of hardlinks to it (own() breaks a link before a write)
shutil.copytree(os.path.join(MOD, "clickhouse"), PRIS + "/clickhouse", ignore=shutil.ignore_patterns("__pycache__"), symlinks=True)
shutil.copytree(os.path.join(MOD, "scripts"), PRIS + "/scripts", ignore=shutil.ignore_patterns("__pycache__"))
if MF: shutil.copy(os.path.join(MOD, "module.json"), PRIS + "/module.json")
def copy(i):
    r = os.path.join(T, "m%03d" % i); os.makedirs(r)
    shutil.copytree(PRIS + "/clickhouse", r + "/clickhouse", symlinks=True, copy_function=os.link)
    shutil.copytree(PRIS + "/scripts", r + "/scripts", copy_function=os.link)
    if MF: os.link(PRIS + "/module.json", r + "/module.json")
    return r
MF_ONLY = {"rogue script placed by scripts/**"}   # the one TREE case whose rule is gated by `if MANIFEST` in clickhouse-check.sh (the scripts/** placement list)
# SELFTEST_COUNT_ONLY=1 needs the NUMBER of cases, not a tree per case: building ~335 hardlink trees (~15k link() calls, 7 s of sys time idle, > 30 s under
# host load; p653) only to count them made the repo-side count-only probe (assembled-unit.sh facts, a 30 s KILL) flaky. Under the hook no tree is
# built and no mutation is applied: the apply/vacuity check is the full run's job (its own CI job); the count is the same list, gate included.
if os.environ.get("SELFTEST_COUNT_ONLY") == "1":
    _n = [0]
    def copy(i): return os.path.join(T, "m%03d" % i)
    def tree_digest(root): _n[0] += 1; return _n[0]
    MUT = [(n, r, lambda root: None) for n, r, _ in MUT]
ctrl = copy(0); roots.append((ctrl, None, None))
for i, (name, rule, fn) in enumerate(MUT, 1):
    if (rule == "MODULE-JSON" or name in MF_ONLY) and not MF: continue  # only these read module.json (the check's `if MANIFEST` gates): they run only with --manifest, never in an assembled repository; every other TREE case is enforced by the allowlist and runs everywhere
    r = copy(i); before = tree_digest(r)
    try: fn(r)
    except SystemExit as e: print("FAIL mutation %r: %s" % (name, e)); bad += 1; continue
    if tree_digest(r) == before: print("FAIL mutation %r changed nothing (vacuous)" % name); bad += 1; continue
    roots.append((r, rule, name))
# SELFTEST_COUNT_ONLY=1: print `would run: N ok` and exit before any check runs. N is counted by the SAME roots list the run iterates (control + every
# mutation that survived the module.json gate above) plus the same rc_case calls; the repo-side guard compares it with the real assembled run.
COUNT_ONLY = os.environ.get("SELFTEST_COUNT_ONLY") == "1"; would = 0
if COUNT_ONLY: would = len(roots); roots = []
batch = os.path.join(T, "batch.txt")
open(batch, "w").write("".join("%s\t%d\t\n" % (r, 1 if MF else 0) for r, _, _ in roots))
out = "" if COUNT_ONLY else subprocess.run(["bash", CHECK, "--batch", batch], capture_output=True, text=True).stdout
res = {}; cur = None
for ln in out.splitlines():
    if ln.startswith("### "): cur = ln[4:].rsplit(" ", 1)[0]; res[cur] = [ln.rsplit(" ", 1)[1], []]
    elif cur: res[cur][1].append(ln)
# ---- the RUNNER, driven for real: the shipped migrate.sh (its three path assignments pointed at scratch dirs) over scratch migrations, a verdict written by the REAL
# policy CLI, and a FAKE clickhouse-client on PATH that records every call and every byte sent on stdin (no server, no docker).
FAKE_CLIENT = r'''#!/usr/bin/env bash
# fake client: log every call; FAKE_SWAP="NAME:TEXT" rewrites that MOUNTED migration at the runner's ledger read (a swap between the check/copy and the send); a call
# without -q is a migration being SENT: its stdin is kept as sent.N
echo "$*" >>"$FAKE_DIR/calls"
args=" $* "
if [ -n "${FAKE_SWAP:-}" ] && [ ! -e "$FAKE_DIR/swapped" ] && [[ $args == *"HAVING max(toUInt8(state)) = 2"* ]]; then
  : >"$FAKE_DIR/swapped"; printf '%s\n' "${FAKE_SWAP#*:}" >"$MIGRATIONS_DIR/${FAKE_SWAP%%:*}"
fi
case "$args" in *" -q "*) ;; *) n=$(find "$FAKE_DIR" -name 'sent.*' | wc -l | tr -d ' '); cat >"$FAKE_DIR/sent.$((n+1))";; esac
exit 0
'''
# fake clickhouse-format (the server's own parser, offline): FAKE_FMT = ok (rc 0, text) | multi (rc 62, "Multi-statements are not allowed") | fail (rc 1) | empty (rc 0, no output)
FAKE_FMT = r'''#!/usr/bin/env bash
cat >/dev/null
case "${FAKE_FMT:-ok}" in
  ok) echo "formatted statement";;
  multi) echo "Code: 62. DB::Exception: Syntax error (. Multi-statements are not allowed)" >&2; exit 62;;
  fail) echo "boom" >&2; exit 1;;
  empty) exit 0;;
esac
'''
# The runner / policy / verdict cases are independent (each builds its own scratch dir): their OUTCOMES are computed in a bounded pool and their REPORTS (the
# ok/bad counts and the FAIL lines) are replayed in CALL ORDER by flush(), so the verdicts and the printed lines are the serial run's. The concurrency cases
# (timing-sensitive races) run only after flush(), alone.
from concurrent.futures import ThreadPoolExecutor as _TPE
import threading as _th
POOL = _TPE(max_workers=max(2, min(6, os.cpu_count() or 2))); PENDING = []; _CTR = _th.Lock()
def flush():
    while PENDING: PENDING.pop(0)()
_rn = [0]
def runner_build(edits=()):
    """a scratch copy of the module's bootstrap/ + migrations/, a fake client, and the runner's paths pointed at them; `edits` are (old, new) pairs applied to migrate.sh
    (each anchor must occur exactly once and the edits must change the file)"""
    with _CTR: _rn[0] += 1; n_ = _rn[0]
    d = os.path.join(T, "rn%03d" % n_); os.makedirs(d)
    boot = d + "/boot"; shutil.copytree(os.path.join(ctrl, "clickhouse/bootstrap"), boot)
    for sub_ in ("vol", "fake", "tmp", "sec", "bin", "fmtbin"): os.mkdir(os.path.join(d, sub_))
    for sf in ("ch_migrator_password", "ch_ledger_password", "ch_admin_password", "ch_app_rw_password", "ch_app_ro_password", "ch_monitor_password", "ch_backup_password"): open(d + "/sec/" + sf, "w").write("x")
    open(d + "/bin/clickhouse-client", "w").write(FAKE_CLIENT); os.chmod(d + "/bin/clickhouse-client", 0o755)
    open(d + "/fmtbin/clickhouse-format", "w").write(FAKE_FMT); os.chmod(d + "/fmtbin/clickhouse-format", 0o755)
    shutil.copytree(os.path.join(ctrl, "clickhouse/migrations"), d + "/mig")
    PATHS = {"migrate.sh": ("verdict=/verdict/verdict; secrets=/run/secrets", "verdict=%s/vol/verdict; secrets=%s/sec" % (d, d)),
             "init.sh": ("boot=/bootstrap; verdict=/verdict/verdict; S=/run/secrets", "boot=%s/boot; verdict=%s/vol/verdict; S=%s/sec" % (d, d, d))}
    texts = {}
    for fn_, (old_, new_) in PATHS.items():
        t0 = open(boot + "/" + fn_).read(); t1 = t0.replace(old_, new_)
        if t1 == t0: raise SystemExit("the path assignments of %s were not found" % fn_)
        texts[fn_] = [t1, t1]
    texts["lib.sh"] = [open(boot + "/lib.sh").read()] * 2
    for ed in edits:
        fn_, old, new = ed if len(ed) == 3 else ("migrate.sh",) + tuple(ed)
        if texts[fn_][1].count(old) != 1: raise SystemExit("runner mutation anchor in %s occurs %d times: %r" % (fn_, texts[fn_][1].count(old), old[:70]))
        texts[fn_][1] = texts[fn_][1].replace(old, new)
    if edits and all(t[0] == t[1] for t in texts.values()): raise SystemExit("runner mutation changed nothing")
    for fn_, (t0, t1) in texts.items(): open(boot + "/" + fn_, "w").write(t1)
    return d
def runner_policy(d, stale=False):
    vf = d + "/vol/verdict"
    if stale: open(vf, "w").write("stale verdict of an earlier run\n")
    return subprocess.run(["python3", "-I", d + "/boot/migration_policy.py", "--verdict", d + "/mig", vf], capture_output=True, text=True, timeout=60)
def runner_run(d, swap=None, env_extra=None, entry="migrate.sh"):
    env_extra = dict(env_extra or {}); nofmt = env_extra.pop("NOFMT", None)   # NOFMT: the formatter is absent from PATH
    env = {"PATH": d + "/bin:" + ("" if nofmt else d + "/fmtbin:") + os.environ["PATH"], "HOME": d + "/tmp", "TMPDIR": d + "/tmp", "MIGRATIONS_DIR": d + "/mig", "FAKE_DIR": d + "/fake", "MIGRATE_LOCK_WAIT": "1"}
    if swap: env["FAKE_SWAP"] = swap
    env.update(env_extra)
    rr = subprocess.run(["bash", d + "/boot/" + entry], env=env, capture_output=True, text=True, stdin=subprocess.DEVNULL, timeout=60)
    cf = d + "/fake/calls"; n = len(open(cf).read().splitlines()) if os.path.exists(cf) else 0
    sent = sorted(f for f in os.listdir(d + "/fake") if f.startswith("sent."))
    return rr, n, [open(d + "/fake/" + f, "rb").read() for f in sent]
def runner_normal(rr):
    """a mutant counts only if it RUNS and speaks only in the runner's own voice: exit 0/1/75 and every stderr line is a `REFUSE:` or `migrate:` line (the fake client writes nothing to stderr).
    Any other stderr line (a `cut`/`sha256sum`/`cat` error, a bash error) means the edit broke something UNRELATED: a harness failure, never a kill"""
    return rr.returncode in (0, 1, 75) and all(l.startswith(("REFUSE: ", "migrate: ")) for l in rr.stderr.splitlines() if l.strip())
# setups: what the policy service did (or failed to do) before the runner starts
def r_policy(d): runner_policy(d)
def r_finding(d): open(d + "/mig/0005_x.sql", "w").write("DROP TABLE app.events;\n"); runner_policy(d, True)
def r_selferr(d): open(d + "/mig/0005_x.sql", "wb").write(b"ALTER TABLE app.events ADD COLUMN z String COMMENT '\xff';\n"); runner_policy(d, True)
def r_noverdict(d): runner_policy(d); os.unlink(d + "/vol/verdict")
def r_emptyverdict(d): runner_policy(d); open(d + "/vol/verdict", "w").close()
def r_added(d): runner_policy(d); open(d + "/mig/0005_x.sql", "w").write("ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String;\n")
# the verdict's last line is its integrity trailer: a case that edits a LINE re-seals, so it still tests that line's own guard and not the trailer's
def vlines(d): return open(d + "/vol/verdict").read().splitlines(True)[:-1]
def vseal(d, L_): b = "".join(L_); open(d + "/vol/verdict", "w").write(b + "verdict-sha256  %s\n" % hashlib.sha256(b.encode()).hexdigest())
def r_extra_line(d): runner_policy(d); vseal(d, vlines(d) + ["0" * 64 + "  0005_ghost.sql  statements=1\n"])
def r_drop_last(d): runner_policy(d); vseal(d, vlines(d)[:-1])
def r_malformed(d): runner_policy(d); vseal(d, vlines(d) + ["not a verdict line\n"])
def r_other_policy(d): runner_policy(d); L = vlines(d); L[0] = "0" * 64 + "  migration_policy.py\n"; vseal(d, L)
def r_trunc_mid(d): runner_policy(d); t = open(d + "/vol/verdict").read(); open(d + "/vol/verdict", "w").write(t[:len(t) // 2])   # cut mid-line: a torn write
def r_trunc_line(d): runner_policy(d); L_ = vlines(d)[:-1]; open(d + "/vol/verdict", "w").write("".join(L_))   # cut at a line boundary, trailer gone with it
def r_no_trailer(d): runner_policy(d); L_ = vlines(d); open(d + "/vol/verdict", "w").write("".join(L_))
def r_body_edit(d): runner_policy(d); t = open(d + "/vol/verdict").read(); open(d + "/vol/verdict", "w").write(t[:10] + ("0" if t[10] != "0" else "1") + t[11:])   # one byte flipped, trailer left as it was
def r_edited_after(d): runner_policy(d); open(d + "/mig/0004_events_add_country.sql", "a").write("-- edited after the policy ran\n")
def rn_outcome(setup, edits, want_rc0, text, calls, swap=None, env_extra=None, sent_ok=None, crash_ok=False, entry="migrate.sh"):
    """-> killed | survived | crashed | control. The shipped runner must behave right; the edited copy must still RUN normally (REFUSE:/migrate: lines only) yet behave differently."""
    def go(ed):
        d = runner_build(ed); setup(d); rr, n, sent = runner_run(d, swap, env_extra, entry)
        right = (rr.returncode == 0) == want_rc0 and text in (rr.stderr + rr.stdout) and (calls is None or n == calls) and (sent_ok is None or sent_ok(d, sent))
        return right, runner_normal(rr)
    r0, _ = go(())
    if not r0: return "control"
    r1, normal = go(edits)
    if not crash_ok and not normal: return "crashed"
    return "survived" if r1 else "killed"
def rn_case(name, setup, edits, want_rc0, text, calls, **kw):
    global ok, bad, would
    if COUNT_ONLY: would += 1; return
    f_ = POOL.submit(rn_outcome, setup, edits, want_rc0, text, calls, **kw)
    PENDING.append(lambda: _rn_report(name, f_.result()))
def _rn_report(name, o):
    global ok, bad
    _ok0 = ok
    if o == "killed": ok += 1
    else: print("FAIL runner case %r: %s" % (name, {"survived": "the edited runner still behaved right (the mutant SURVIVED)", "crashed": "the edited runner CRASHED instead of returning a normal different verdict", "control": "the shipped runner did not behave as required"}.get(o, o))); bad += 1
    if ok > _ok0: print("MUTATION-RED: runner %s" % name)
def rn_selfcheck():
    global ok, bad, would
    if COUNT_ONLY: would += 2; return
    f1_ = POOL.submit(rn_outcome, r_noverdict, [("LC_COLLATE=C\n", "LC_COLLATE=C  # a no-op edit\n")], False, "no verdict at", 0)
    f2_ = POOL.submit(rn_outcome, r_noverdict, [("LC_COLLATE=C\n", "LC_COLLATE=C\ncut -d' ' -f1 /nonexistent-file\n")], False, "no verdict at", 0)
    PENDING.append(lambda: _rn_self(f1_.result(), f2_.result()))
def _rn_self(o, o2):
    global ok, bad
    if o == "survived": ok += 1
    else: print("FAIL runner harness self-check: a no-op edit was reported %r, not 'survived'" % o); bad += 1
    o = o2
    if o == "crashed": ok += 1
    else: print("FAIL runner harness self-check: an edit that makes an UNRELATED command fail was reported %r, not 'crashed' (a harness failure, never a kill)" % o); bad += 1
for r, rule, name in roots:
    _ok0 = ok
    rc, lines = res.get(r, ["?", []])
    if DUMP and rule:
        fl = [l for l in lines if l.startswith("FAIL " + rule + ":")]; print("DUMP\t%s\t%s" % (name, fl[0][len("FAIL " + rule + ": "):] if fl else "")); continue
    if name and name.startswith("parity"):
        d = runner_build(); shutil.rmtree(d + "/mig"); shutil.copytree(os.path.join(r, "clickhouse/migrations"), d + "/mig")
        pr = runner_policy(d, True); rr, ncalls, _ = runner_run(d)
        run_ref = pr.returncode == 1 and "REFUSE: statements:" in pr.stderr and rr.returncode == 1 and ncalls == 0 and "no verdict at" in rr.stderr
        run_acc = pr.returncode == 0 and os.path.exists(d + "/vol/verdict") and "policy:" not in rr.stderr   # an ACCEPT statement: the policy writes a verdict and the runner gets PAST its policy gate (a destructive file is then refused for its own reason)
        chk_ref = any(l.startswith(("FAIL MIGRATION:", "FAIL SCHEMA:")) for l in lines)
        want = rule != "ACCEPT"
        if DUMP: print("DUMP\t%s\t%s" % (name, next((l[len("FAIL " + rule + ": "):] for l in lines if l.startswith("FAIL " + rule + ":")), "")))
        elif chk_ref == want and (run_ref if want else run_acc) and (not want or (any(l.startswith("FAIL " + rule + ":") and MSG.get(name, "") in l for l in lines) and name in MSG and MSG[name] in pr.stderr)): ok += 1
        else: print("FAIL %r: check refused=%s policy+runner refused=%s, expected both %s (policy said %r, runner said %r)" % (name, chk_ref, run_ref, want, pr.stderr[:160], rr.stderr[:100])); bad += 1
        if ok > _ok0 and want: print("MUTATION-RED: %s" % name)
        continue
    if rule is None:
        if rc == "0" and "FAIL 0" in lines: ok += 1
        else: print("FAIL control is not green (rc %s): %s" % (rc, [l for l in lines if l.startswith("FAIL ")][:6])); bad += 1
    elif any(l.startswith("FAIL " + rule + ":") and MSG.get(name, "") in l for l in lines) and rc == "1" and name in MSG: ok += 1
    elif DUMP: pass
    else: print("FAIL %r: rule %s did not go RED WITH ITS MESSAGE %r (rc %s, got %s)" % (name, rule, MSG.get(name), rc, sorted({l[:90] for l in lines if l.startswith("FAIL ") and l != "FAIL 0"})[:3])); bad += 1
    if ok > _ok0 and rule is not None: print("MUTATION-RED: %s" % name)

# keeps: a LEGITIMATE respelling of a quiet / firing exp_alerts must keep the FULL check green (serial: one check run each, counted like a case)
def keep_case(name, mutate):
    global ok, bad, would
    if COUNT_ONLY: would += 1; return
    r = copy(800 + keep_case.n); keep_case.n += 1
    mutate(r)
    p = subprocess.run(["bash", CHECK] + (["--manifest"] if MF else []) + ["--root", r], capture_output=True, text=True)
    if p.returncode == 0 and "FAIL 0" in p.stdout: ok += 1
    else: print("FAIL keep %r: a legitimate edit went red: %s" % (name, [l for l in p.stdout.splitlines() if l.startswith("FAIL ")][:3])); bad += 1
keep_case.n = 0
OTC = C + "observability/alerts/clickhouse.rules.test.yml"
keep_case("a quiet case written exp_alerts: [ ]", sub(OTC, "exp_alerts: []", "exp_alerts: [ ]", True))
keep_case("a quiet case with a trailing comment", sub(OTC, "exp_alerts: []", "exp_alerts: []  # quiet", True))
keep_case("a firing list under a key with a comment", sub(OTC, "exp_alerts:\n", "exp_alerts: # fires\n", True))
# ---- the policy's exit status: 0 clean, 1 findings, 2 it could not judge (nothing readable to classify). A nonzero status leaves NO verdict, so the runner refuses
# and never calls the client.
def exit_case(name, want_rc, mutate, want_text):
    global ok, bad, would
    if COUNT_ONLY: would += 1; return
    def go_():
        d = runner_build()
        if mutate: mutate(d + "/mig")
        pr = runner_policy(d, True); rr, ncalls, _ = runner_run(d)
        return pr, rr, ncalls, os.path.exists(d + "/vol/verdict")
    f_ = POOL.submit(go_)
    PENDING.append(lambda: _exit_report(name, want_rc, want_text, *f_.result()))
def _exit_report(name, want_rc, want_text, pr, rr, ncalls, vexists):
    global ok, bad
    if pr.returncode == want_rc and want_text in pr.stderr and (want_rc == 0 and rr.returncode == 0 or want_rc != 0 and rr.returncode != 0 and ncalls == 0 and not vexists): ok += 1
    else: print("FAIL exit case %r: policy rc %s (want %s), stderr %r, runner rc %s, client calls %s" % (name, pr.returncode, want_rc, pr.stderr[:120], rr.returncode, ncalls)); bad += 1
def put_bytes(n, b):
    def f(d): open(os.path.join(d, n), "wb").write(b)
    return f
def rm_all(d):
    for f in os.listdir(d): os.remove(os.path.join(d, f))
def sql_dir(d): os.mkdir(os.path.join(d, "0005_dir.sql"))
# ---- PERMANENT detector-level mutations: each case feeds one input to the policy as it is (it must be judged as `want`), then feeds the SAME input
# to a temp copy of the policy with ONE edit (each anchor asserted to occur exactly once, so the edit provably changed it): the copy must NOT be
# judged the same way. A fix that nothing exercises, or an edit that changes nothing, turns the case red.
AC = "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z "
MVH = "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO app.events_hourly AS SELECT tenant_id FROM app.events"
CTV = "CREATE TABLE IF NOT EXISTS app.events (tenant_id UInt64, event_type String, event_time DateTime, z String EPHEMERAL) ENGINE = MergeTree PARTITION BY toYYYYMM(event_time) ORDER BY (tenant_id, event_type, event_time) TTL event_time + INTERVAL 13 MONTH DELETE;\n"
MV3 = "0003_events_hourly_mv.sql"
MUTCASES = [
 ("heredoc literal lexed", "0005_x.sql", AC + "String COMMENT $$'$$; DROP TABLE app.events; ALTER TABLE app.events COMMENT COLUMN x $$'$$;\n", [("if close >= 0:", "if False:")], 1, "exactly ONE statement"),
 ("# outside a literal is refused", "0005_x.sql", "# x\n" + AC + "String;\n", [('        if c == "#": errs.append(', '        if False: errs.append(')], 1, "P-LEX: '#' outside"),
 ("unterminated literal is refused", "0005_x.sql", AC + "String COMMENT 'abc;\n", [('if k >= n: errs.append("P-LEX: an unterminated %s', 'if False: errs.append("P-LEX: an unterminated %s')], 1, "an unterminated '"),
 ("unterminated block comment is refused", "0005_x.sql", AC + "String /* abc;\n", [('if depth: errs.append("P-LEX: an unterminated /*', 'if False: errs.append("P-LEX: an unterminated /*')], 1, "unterminated /*"),
 ("non-ASCII outside literals is refused", "0005_x.sql", "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS z String;\n", [("elif not (32 <= ord(c) < 127):", "elif False:")], 1, "U+00A0"),
 ("CR inside a line comment is refused", "0005_x.sql", "-- a\rALTER TABLE app.events COMMENT COLUMN user_id 'x\nTRUNCATE TABLE app.events; --';\n", [('if "\\r" in text[i:k]: errs.append("P-LEX: a carriage return inside a line comment', 'if False: errs.append("P-LEX: a carriage return inside a line comment')], 1, "carriage return inside a line comment"),
 ("CR outside literals is refused", "0005_x.sql", AC + "String;\r\n", [('elif c == "\\r": errs.append', 'elif False: errs.append')], 1, "carriage return outside a literal"),
 ("nested block comments nest", "0005_x.sql", AC + "String /* a /* b */ DROP TABLE x; */;\n", [('if text.startswith("/*", k): depth += 1; k += 2', 'if False: depth += 1; k += 2')], 0, ""),
 ("// outside a literal is refused", "0005_x.sql", "ALTER TABLE app.events COMMENT COLUMN user_id 'x'; // ; DROP TABLE app.events;\n", [('        elif c == "/" and text[i + 1:i + 2] == "/": errs.append(', '        elif False: errs.append(')], 1, "P-LEX: '//' outside"),
 ("double-quoted names are identifiers", "0005_x.sql", AC + "String DEFAULT \"file\"('/etc/passwd');\n", [('cur.append(("s" if c == "\'" else "b", text[i:k + 1]))', 'cur.append(("s", text[i:k + 1]))')], 1, "file(...) is not an allowlisted"),
 ("a quoted system name is still system", "0005_x.sql", AC + "String DEFAULT \"system\".\"tables\".\"name\";\n", [('if any((unq(t).upper() if t[0] in "wb" else "") in', 'if any((t[1].upper() if t[0] == "w" else "") in')], 1, "a migration may not name"),
 ("a backslash in a quoted identifier is refused", "0005_x.sql", "ALTER TABLE app.events ADD PROJECTION IF NOT EXISTS p9 (SELECT \"sy\\x73tem\".\"tables\".\"name\" ORDER BY tenant_id);\n", [('if c != "\'" and "\\\\" in text[i:k + 1]: errs.append(', 'if False: errs.append(')], 1, "P-LEX: a backslash inside a quoted identifier"),
 ("a qualified name outside the three positions is refused", "0005_x.sql", "ALTER TABLE app.events ADD PROJECTION IF NOT EXISTS p9 (SELECT otherdb.t.x ORDER BY tenant_id);\n", [("        for q in dot_problems(st, W): fail(", "        for q in []: fail(")], 1, "P-QUALIFIED"),
 ("the object's database must be the application database", "0005_x.sql", "ALTER TABLE otherdb.events ADD COLUMN IF NOT EXISTS z String;\n", [("unq(st[j]).lower() == APP_DB)", "True)")], 1, "the object must be named"),
 ("a view target's database must be the application database", MV3, "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO otherdb.events_hourly AS SELECT tenant_id FROM app.events;\n", [("unq(st[j + 1]).lower() == APP_DB)", "True)")], 1, "must read TO app.<table>"),
 ("a view source's database must be the application database", MV3, "CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv TO app.events_hourly AS SELECT tenant_id FROM otherdb.events;\n", [("unq(st[k + 1]).lower() == APP_DB and", "True and")], 1, "may only read FROM/JOIN plain"),
 ("a statement just under the minimum length", "0005_x.sql", "ALTER TABLE x;\n", [("if len(st) < 4:", "if len(st) < 3:")], 1, "P-SHORT"),
 ("ALTER with no action", "0005_x.sql", "ALTER TABLE app.events;\n", [("if not st[j:] or any(not a for a in acts)", "if False")], 1, "P-ALTER-EMPTY"),
 ("ADD COLUMN column TTL", "0005_x.sql", AC + "String TTL event_time + INTERVAL 1 SECOND;\n", [('        if bad: fail("SCHEMA", "%s: P-COLUMN-CLAUSE', '        if False: fail("SCHEMA", "%s: P-COLUMN-CLAUSE')], 1, "P-COLUMN-CLAUSE"),
 ("CREATE column EPHEMERAL", "0005_x.sql", CTV, [('        if bad: fail("SCHEMA", "%s: P-COLUMN-CLAUSE', '        if False: fail("SCHEMA", "%s: P-COLUMN-CLAUSE')], 1, "EPHEMERAL"),
 ("ADD COLUMN type allowlist", "0005_x.sql", "ALTER TABLE app.events ADD COLUMN IF NOT EXISTS total_price DOUBLE;\n", [("or U(el[k + 1]) not in COL_TYPES:", "or False:")], 1, "type outside the allowlist"),
 ("ADD COLUMN tail is a closed world", "0005_x.sql", AC + "UInt8 garbage here;\n", [('        if junk: fail("SCHEMA", "%s: P-COLUMN-TAIL', '        if False: fail("SCHEMA", "%s: P-COLUMN-TAIL')], 1, "P-COLUMN-TAIL"),
 ("a column expression may not use IN", "0005_x.sql", AC + "UInt8 DEFAULT user_id IN (2, 3);\n", [('if t[0] == "w" and (U(t) in EXPR_DENY or', 'if t[0] == "w" and (False or')], 1, "P-EXPR"),
 ("a column expression may not use a dot", "0005_x.sql", AC + "UInt8 DEFAULT app.events.x;\n", [('if t[0] == "p" and t[1] not in EXPR_PUNCT:', 'if False:')], 1, "P-EXPR"),
 ("ALTER per-query SETTINGS", "0005_x.sql", AC + "String SETTINGS mutations_sync = 2;\n", [("                if bt: fail(", "                if False: fail(")], 1, "P-TRAILING"),
 ("ADD INDEX type allowlist", "0005_x.sql", "ALTER TABLE app.events ADD INDEX IF NOT EXISTS i9 user_id TYPE hypothesis GRANULARITY 1;\n", [("ew[ti + 1] not in SKIP_TYPES:", "False:")], 1, "skip index must be"),
 ("ADD INDEX tail", "0005_x.sql", "ALTER TABLE app.events ADD INDEX IF NOT EXISTS i9 user_id TYPE minmax GRANULARITY 1 junk;\n", [("        if not (okgap and okt): fail(", "        if False: fail(")], 1, "P-INDEX-TAIL"),
 ("COMMENT COLUMN tail", "0005_x.sql", "ALTER TABLE app.events COMMENT COLUMN user_id 'c' garbage;\n", [('        if bad: fail("MIGRATION", "%s: P-ACTION-TAIL', '        if False: fail("MIGRATION", "%s: P-ACTION-TAIL')], 1, "P-ACTION-TAIL"),
 ("ON CLUSTER", "0005_x.sql", "ALTER TABLE app.events ON CLUSTER c ADD COLUMN IF NOT EXISTS z String;\n", [('if any(W[k] == "ON" and', 'if False and any(W[k] == "ON" and')], 1, "P-CLUSTER"),
 ("MV body SETTINGS", MV3, MVH + " SETTINGS max_threads = 1;\n", [("            if bw: fail(", "            if False: fail(")], 1, "P-MV-BODY"),
 ("MV body FORMAT", MV3, MVH + " FORMAT CSV;\n", [("            if bw: fail(", "            if False: fail(")], 1, "P-MV-BODY"),
 ("MV body INTO OUTFILE", MV3, MVH + " INTO OUTFILE 'x';\n", [("            if bw: fail(", "            if False: fail(")], 1, "P-MV-BODY"),
 ("MV comma join", MV3, MVH + ", otherdb.t;\n", [('                        elif d == 0 and t == ("p", ","):', "                        elif False:")], 1, "P-MV-COMMA-JOIN"),
 ("a classifier exception is a refusal (P-INTERNAL)", "0005_x.sql", "CREATE TABLE app.x;\n", [("    try: return _classify(files, min_ttl)\n    except Exception as e:", "    try: return _classify(files, min_ttl)\n    except ZeroDivisionError as e:")], 1, "P-INTERNAL", True),
 ("undecodable bytes exit 2, never the findings code", "0005_x.sql", b"ALTER TABLE app.events ADD COLUMN z String COMMENT '\xff\xfe';\n", [('    except SelfError as e: return 2, [("POLICY"', '    except SelfError as e: return 1, [("POLICY"')], 2, "P-SELF"),
]
def mut_outcome(name, fname, text, edits, want_rc, want_text, crash_ok=False):
    """-> "killed" | "survived" | "crashed" | "anchor" | "nochange" | "control". A mutant is KILLED only if the edited policy returns a NORMAL verdict (no traceback, no
    P-INTERNAL, rc not 2 unless the row expects 2) that differs from the expected one; a mutant that merely crashes is "crashed" (a harness failure naming the row)
    unless the row is flagged crash_ok (the row that tests the P-INTERNAL wrapper itself)."""
    src = open(os.path.join(ctrl, "clickhouse/bootstrap/migration_policy.py"), encoding="utf-8").read()
    def run(policy_text, tag):
        d = os.path.join(T, "mc_%d_%s" % (abs(hash(name)), tag))
        os.makedirs(d, exist_ok=True); shutil.copytree(os.path.join(ctrl, "clickhouse/migrations"), d + "/mig", dirs_exist_ok=True)
        open(d + "/pol.py", "w", encoding="utf-8").write(policy_text)
        open(os.path.join(d, "mig", fname), "wb").write(text if isinstance(text, bytes) else text.encode("utf-8"))
        r = subprocess.run(["python3", "-I", d + "/pol.py", d + "/mig"], capture_output=True, text=True)
        return r.returncode, r.stderr
    mut = src
    for old, new in edits:
        if mut.count(old) != 1: print("FAIL mutation case %r: anchor occurs %d times: %r" % (name, mut.count(old), old[:70])); return "anchor"
        mut = mut.replace(old, new)
    if mut == src: return "nochange"
    rc0, err0 = run(src, "f")
    if not (rc0 == want_rc and want_text in err0): return "control"
    rc1, err1 = run(mut, "m")
    if not crash_ok and (any(l.strip() and not l.startswith("REFUSE: ") for l in err1.splitlines()) or "P-INTERNAL" in err1 or (rc1 == 2 and want_rc != 2)): return "crashed"   # a normal verdict is REFUSE: lines only (a traceback or a SyntaxError prints other lines)
    return "survived" if (rc1 == want_rc and want_text in err1) else "killed"
def mut_case(name, fname, text, edits, want_rc, want_text, crash_ok=False):
    global ok, bad, would
    if COUNT_ONLY: would += 1; return
    f_ = POOL.submit(mut_outcome, name, fname, text, edits, want_rc, want_text, crash_ok)
    PENDING.append(lambda: _mut_report(name, f_.result()))
def _mut_report(name, o):
    global ok, bad
    _ok0 = ok
    if o == "killed": ok += 1
    elif o != "anchor": print("FAIL mutation case %r: %s" % (name, {"survived": "the edited policy still judged the input the same way (the mutant SURVIVED)", "crashed": "the edited policy CRASHED (traceback / P-INTERNAL / rc 2) instead of returning a normal different verdict: that is not a kill", "nochange": "the edit changed nothing", "control": "the real policy did not give the expected verdict"}[o])); bad += 1
    else: bad += 1
    if ok > _ok0: print("MUTATION-RED: policy %s" % name)
def mut_selfcheck():
    """the harness itself: an edit that APPLIES but changes no behaviour must be reported as survived (else every row above could be a vacuous kill)"""
    global ok, bad, would
    if COUNT_ONLY: would += 1; return
    f_ = POOL.submit(mut_outcome, "selfcheck: a no-op edit survives", "0005_x.sql", "ALTER;\n", [("if len(st) < 4:", "if (len(st) < 4):")], 1, "P-SHORT")
    PENDING.append(lambda: _mut_self(f_.result()))
def _mut_self(o):
    global ok, bad
    if o == "survived": ok += 1
    else: print("FAIL mutation harness self-check: a no-op edit was reported %r, not 'survived'" % o); bad += 1
# ---- runner cases: (name, setup, mutant edits, right behaviour). A case passes when the shipped runner behaves right AND the edited copy runs normally yet behaves differently.
ORIG = lambda n: open(os.path.join(ctrl, "clickhouse/migrations", n), "rb").read()
ALL4 = ["0001_events.sql", "0002_events_hourly.sql", "0003_events_hourly_mv.sql", "0004_events_add_country.sql"]
SENT_ORIG = lambda d, sent: sent == [ORIG(n) for n in ALL4]
G_EXISTS = '[ -f "$vf" ] && [ -s "$vf" ] ||'
L = lambda old, new: ("lib.sh", old, new)
GATE_OFF = [L(G_EXISTS, "true ||"), L('vtxt=$(cat -- "$vf") ||', 'vtxt=$(cat -- "$vf" 2>/dev/null) ||')]   # the gate is off AND the verdict read stays quiet, so the mutant keeps speaking in the runner's own voice
FORGE = [L(G_EXISTS, '[ -n "${MIGRATE_POLICY_RECEIPT:-}" ] && { for bn in "${names[@]}"; do vnames+=("$bn"); vsums+=("$(sha256sum <"$m/$bn" | cut -d\' \' -f1)"); done; return 0; }; ' + G_EXISTS)]
HASH_TOL = ("migrate.sh", '= "${vsums[$k]}" ] ||', '= "${vsums[$k]:-}" ] ||')   # a file the (mutated) verdict check let through without a hash must still be refused in the runner's own voice
SETCHK = '[ "${vnames[*]-}" = "${names[*]}" ] && [ "${#vnames[@]}" -eq "${#names[@]}" ] ||'
FIRSTCHK = '[ "$vfirst" = "$mypol  migration_policy.py" ] ||'
MALFORMED = '|| { echo "REFUSE: policy: malformed verdict line (each is: sha256, file name, statements=1)" >&2; exit 1; }'
def r_two_stmts(d): runner_policy(d); L_ = vlines(d); L_[-1] = L_[-1].replace("statements=1", "statements=2"); vseal(d, L_)
def r_no_stmts(d): runner_policy(d); L_ = vlines(d); L_[-1] = L_[-1].replace("  statements=1", ""); vseal(d, L_)
INIT_CALL = 'policy_verdict_check "${MIGRATIONS_DIR:-/migrations}" "$verdict" "$boot"\n'
RN_CASES = [
 ("runner: files the policy accepted are applied, byte for byte (the fake client receives every file)", r_policy, [L(FIRSTCHK, "false ||")], True, "migrate: 4 applied, 4 total", None, {"sent_ok": SENT_ORIG}),
 ("runner: the server's parser sees TWO statements in a file the policy accepted: refused naming both counts, the client is never called", r_policy, [("migrate.sh", '  server_single_statement "$priv/$b" "$b"', '  true "$priv/$b" "$b"')], False, "REFUSE: server-parser: 0001_events.sql: the policy counted statements=1, the server's own parser", 0, {"env_extra": {"FAKE_FMT": "multi"}}),
 ("runner: the server's parser fails (nonzero, output on stderr): refused, the client is never called", r_policy, [L('if ! out=$(clickhouse-format <"$f" 2>&1) || [ -z "$out" ]; then', 'if { out=$(clickhouse-format <"$f" 2>&1) || true; } && [ -z "$out" ]; then')], False, "does not see exactly 1 statement (boom)", 0, {"env_extra": {"FAKE_FMT": "fail"}}),
 ("runner: the server's parser prints nothing with rc 0: refused (an empty parse is not one statement), the client is never called", r_policy, [L('if ! out=$(clickhouse-format <"$f" 2>&1) || [ -z "$out" ]; then', 'if ! out=$(clickhouse-format <"$f" 2>&1); then')], False, "does not see exactly 1 statement", 0, {"env_extra": {"FAKE_FMT": "empty"}}),
 ("runner: the server's parser is ABSENT: refused, never skipped, the client is never called", r_policy, [L('command -v clickhouse-format >/dev/null 2>&1 || {', 'command -v clickhouse-format >/dev/null 2>&1 && {')], False, "clickhouse-format is not available here", 0, {"env_extra": {"NOFMT": "1"}}),
 ("runner: a file the policy refuses leaves no verdict: refused, the client is never called", r_finding, GATE_OFF, False, "no verdict at", 0, {}),
 ("runner: a policy self-error (undecodable file) leaves no verdict: refused, the client is never called", r_selferr, GATE_OFF, False, "no verdict at", 0, {}),
 ("runner: a forged old receipt variable does not help a refused file", r_finding, FORGE, False, "no verdict at", 0, {"env_extra": {"MIGRATE_POLICY_RECEIPT": "0" * 64, "MIGRATE_POLICY_MODE": "receipt"}}),
 ("runner: a missing verdict is refused (fail closed), the client is never called", r_noverdict, GATE_OFF, False, "no verdict at", 0, {}),
 ("runner: an empty verdict is refused, the client is never called", r_emptyverdict, [L('[ -s "$vf" ]', '[ -e "$vf" ]')], False, "no verdict at", 0, {}),
 ("runner: a verdict written by another policy file is refused", r_other_policy, [L(FIRSTCHK, "true ||")], False, "was not written by this runner", 0, {}),
 ("runner: a verdict claiming two statements in a file is refused (the client would run both)", r_two_stmts, [L("statements=1$ ]]", "statements=[0-9]$ ]]")], False, "malformed verdict line", 0, {}),
 ("runner: a verdict line without the statements field is refused", r_no_stmts, [L("\\ \\ statements=1$ ]]", "(\\ \\ statements=1)?$ ]]")], False, "malformed verdict line", 0, {}),
 ("runner: a present file the verdict does not list is refused, the client is never called", r_added, [L(SETCHK, "true ||"), HASH_TOL], False, "does not list exactly", 0, {}),
 ("runner: a verdict entry without a file is refused, the client is never called", r_extra_line, [L(SETCHK, "true ||")], False, "does not list exactly", 0, {}),
 ("runner: a verdict missing a present file is refused, the client is never called", r_drop_last, [L(SETCHK, "true ||"), HASH_TOL], False, "does not list exactly", 0, {}),
 ("runner: a verdict cut off mid-line (a torn write) is refused as torn, the client is never called", r_trunc_mid, [L('[ -n "$vok" ] ||', 'true ||')], False, "the verdict is torn or incomplete", 0, {}),
 ("runner: a verdict cut at a line boundary (trailer gone) is refused as torn, the client is never called", r_trunc_line, [L('[ -n "$vok" ] ||', 'true ||')], False, "the verdict is torn or incomplete", 0, {}),
 ("runner: a verdict with no integrity trailer is refused as torn, the client is never called", r_no_trailer, [L('[ -n "$vok" ] ||', 'true ||')], False, "the verdict is torn or incomplete", 0, {}),
 ("runner: a verdict whose body no longer hashes to its trailer is refused as torn, the client is never called", r_body_edit, [L('[ -n "$vok" ] ||', 'true ||')], False, "the verdict is torn or incomplete", 0, {}),
 ("runner: a malformed verdict line is refused, the client is never called", r_malformed, [L(MALFORMED, "|| continue")], False, "malformed verdict line", 0, {}),
 ("runner: a file edited after the policy ran is refused, the client is never called", r_edited_after, [('[ "$(sha256sum <"$priv/$b" | cut -d\' \' -f1)" = "${vsums[$k]}" ] ||', "true ||")], False, "differs from the bytes the policy accepted", 0, {}),
 ("runner: a mounted file swapped at the ledger read is NOT what is sent (the private copy is)", r_policy, [('files+=("$priv/$b")', 'files+=("$M/$b")')], True, "migrate: 4 applied, 4 total", None, {"swap": "0004_events_add_country.sql:ALTER TABLE app.events DROP COLUMN country;", "sent_ok": SENT_ORIG}),
 ("init: with no verdict NOTHING is sent to the database (zero client calls, not even its own ledger and roles scripts)", r_noverdict, [("init.sh", INIT_CALL, "")], False, "no verdict at", 0, {"entry": "init.sh"}),
 ("init: a verdict written by another policy file sends nothing to the database", r_other_policy, [("init.sh", INIT_CALL, "")], False, "was not written by this runner", 0, {"entry": "init.sh"}),
 ("init: with a valid verdict it proceeds (its scripts, then the migrations)", r_policy, [L(FIRSTCHK, "false ||")], True, "migrate: 4 applied, 4 total", None, {"entry": "init.sh"}),
]
# ---- the policy CLI's `--verdict` mode (what the compose `policy` service runs): strict detector-level mutations, like MUTCASES. check(rc, stderr, stdout, verdict_path, pol_path, mig_dir) -> bool
def expect_verdict(pol, md):
    me = hashlib.sha256(open(pol, "rb").read()).hexdigest()
    b = "%s  migration_policy.py\n" % me + "".join("%s  %s  statements=1\n" % (hashlib.sha256(open(os.path.join(md, f), "rb").read()).hexdigest(), f) for f in sorted(os.listdir(md)) if f.endswith(".sql"))
    return b + "verdict-sha256  %s\n" % hashlib.sha256(b.encode()).hexdigest()
_cl = [0]
def cli_outcome(setup, pre, edits, check, crash_ok=False):
    src = open(os.path.join(ctrl, "clickhouse/bootstrap/migration_policy.py"), encoding="utf-8").read()
    def build(ed):
        t = src
        for old, new in pre + ed:
            if t.count(old) != 1: raise SystemExit("verdict case anchor occurs %d times: %r" % (t.count(old), old[:70]))
            t = t.replace(old, new)
        return t
    def run(t):
        with _CTR: _cl[0] += 1; n_ = _cl[0]
        d = os.path.join(T, "cl%03d" % n_); os.makedirs(d)
        shutil.copytree(os.path.join(ctrl, "clickhouse/migrations"), d + "/mig"); setup(d + "/mig")
        open(d + "/pol.py", "w", encoding="utf-8").write(t); vf = d + "/verdict"; open(vf, "w").write("stale verdict of an earlier run\n")
        r = subprocess.run(["python3", "-I", d + "/pol.py", "--verdict", d + "/mig", vf], capture_output=True, text=True, timeout=60)
        return r, check(r.returncode, r.stderr, r.stdout, vf, d + "/pol.py", d + "/mig")
    base = build([])
    mut = build(edits)
    if mut == base: return "nochange"
    r0, right0 = run(base)
    if not right0: return "control"
    r1, right1 = run(mut)
    if not crash_ok and (r1.returncode not in (0, 1, 2) or any(l.strip() and not l.startswith("REFUSE: ") for l in r1.stderr.splitlines())): return "crashed"
    return "survived" if right1 else "killed"
def cli_case(name, setup, pre, edits, check):
    global ok, bad, would
    if COUNT_ONLY: would += 1; return
    f_ = POOL.submit(cli_outcome, setup, pre, edits, check)
    PENDING.append(lambda: _cli_report(name, f_.result()))
def _cli_report(name, o):
    global ok, bad
    _ok0 = ok
    if o == "killed": ok += 1
    else: print("FAIL verdict case %r: %s" % (name, {"survived": "the edited policy still did the right thing (the mutant SURVIVED)", "crashed": "the edited policy CRASHED instead of returning a normal different verdict", "control": "the shipped policy did not do the required thing", "nochange": "the edit changed nothing"}.get(o, o))); bad += 1
    if ok > _ok0: print("MUTATION-RED: verdict %s" % name)
def cli_selfcheck():
    global ok, bad, would
    if COUNT_ONLY: would += 1; return
    f_ = POOL.submit(cli_outcome, s_none, [], [("        if want: lk = take_lock(argv[2])\n", "        if want: lk = take_lock(argv[2])  # no-op\n")], lambda rc, e, o_, vf, pol, md: rc == 0)
    PENDING.append(lambda: _cli_self(f_.result()))
def _cli_self(o):
    global ok, bad
    if o == "survived": ok += 1
    else: print("FAIL verdict harness self-check: a no-op edit was reported %r, not 'survived'" % o); bad += 1
def s_none(md): pass
def s_find(md): open(os.path.join(md, "0005_x.sql"), "w").write("DROP TABLE app.events;\n")
def s_bad2(md): open(os.path.join(md, "0005_x.sql"), "wb").write(b"ALTER TABLE app.events ADD COLUMN z String COMMENT '\xff';\n")
def s_empty2(md):
    for f in os.listdir(md): os.remove(os.path.join(md, f))
def s_dir2(md): os.mkdir(os.path.join(md, "0005_dir.sql"))
CLI_OK = lambda rc, e, o_, vf, pol, md: rc == 0 and os.path.exists(vf) and open(vf).read() == expect_verdict(pol, md) and not os.path.exists(vf + ".tmp")
NO_VERDICT = lambda want_rc, text="": (lambda rc, e, o_, vf, pol, md: rc == want_rc and text in e and not os.path.exists(vf) and not os.path.exists(vf + ".tmp"))
CLI_CASES = [
 ("verdict: a clean directory exits 0 and writes exactly the verdict (policy sha256, then sha256 + name per file), replacing a stale one", s_none, [], [("            os.replace(tmp, argv[2])\n", "            pass\n")], CLI_OK),
 ("verdict: it is renamed into place, never written in place", s_none, [("            os.replace(tmp, argv[2])\n", "            print('MID', open(argv[2]).read().startswith('stale')); os.replace(tmp, argv[2])\n")], [('            tmp = write_temp(argv[2], verdict_text(digests, names, facts["statements"]))\n', '            tmp = argv[2]; open(tmp, "w", encoding="utf-8").write(verdict_text(digests, names, facts["statements"]))\n')], lambda rc, e, o_, vf, pol, md: rc == 0 and "MID True" in o_),
 ("verdict: it names the policy file's own bytes", s_none, [], [('me = hashlib.sha256(fh.read()).hexdigest()', 'me = "0" * 64')], CLI_OK),
 ("verdict: every line carries statements=1 (the count the policy's lexer found)", s_none, [], [('"%s  %s  statements=%d\\n" % (digests[f], f, counts.get(f, 0))', '"%s  %s\\n" % (digests[f], f)')], CLI_OK),
 ("verdict: it hashes the bytes that were classified", s_none, [], [("digests[f] = hashlib.sha256(raw).hexdigest()", 'digests[f] = hashlib.sha256(b"").hexdigest()')], CLI_OK),
 ("verdict: findings leave NO verdict (a stale one is removed)", s_find, [], [("        if errs:\n            if want: remove_stale(argv[2])\n", "        if errs:\n            pass\n")], NO_VERDICT(1)),
 ("verdict: an empty migrations directory exits 2 and leaves no verdict", s_empty2, [], [('    if not names: raise SelfError("no migration files in %s" % d)', '    if False: raise SelfError("no migration files in %s" % d)')], NO_VERDICT(2)),
 ("verdict: undecodable bytes exit 2 and leave no verdict", s_bad2, [], [("except (OSError, UnicodeDecodeError) as e: raise SelfError", "except (OSError, ZeroDivisionError) as e: raise SelfError")], NO_VERDICT(2, "cannot read")),
 ("verdict: a .sql that is a directory exits 2 and leaves no verdict", s_dir2, [], [("except (OSError, UnicodeDecodeError) as e: raise SelfError", "except (UnicodeDecodeError, ZeroDivisionError) as e: raise SelfError")], NO_VERDICT(2, "cannot read")),
]
# ---- the policy service under CONCURRENCY (two deploys of one stack at once): the verdict has ONE writer at a time (an flock held for the whole classify-and-write), is renamed into
# place so a reader never sees it half-written, and a lock left by a dead process is not a lock. Each case runs the shipped policy and the same policy with ONE guard removed.
# The probe child loads the (possibly mutated) policy by path and wraps its classifier to (a) mark the section it is in, so two runs inside it at once are SEEN, (b) hold it a few
# ms so the overlap is real, and (c) pause between opening the verdict file and filling it, so an in-place write is SEEN by the reader thread.
import threading, time, signal, fcntl
from concurrent.futures import ThreadPoolExecutor
PROBE = r"""
# one long-lived worker per side of a pair: the policy is imported once and run for each round it is handed (a process per round spent ~60% of the suite's CPU on interpreter start-up)
import contextlib, importlib.util, io, os, sys, time, traceback
pol, base, idx, rounds = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
spec = importlib.util.spec_from_file_location("migration_policy", pol); m = importlib.util.module_from_spec(spec); spec.loader.exec_module(m)
orig, ovt = m.verdict, m.verdict_text
cur = [""]
def v(*a, **k):
    d = cur[0]; mark = os.path.join(d, "inside"); made = False
    try: os.close(os.open(mark, os.O_CREAT | os.O_EXCL | os.O_WRONLY)); made = True
    except FileExistsError: open(os.path.join(d, "overlap"), "a").write(idx + "\n")
    time.sleep(0.004)
    try: return orig(*a, **k)
    finally:
        if made: os.unlink(mark)
def vt(*a, **k): time.sleep(0.01); return ovt(*a, **k)
m.verdict, m.verdict_text = v, vt
for r in rounds:
    d = os.path.join(base, r); cur[0] = d
    while not os.path.exists(os.path.join(d, "arm")): time.sleep(0.0005)
    open(os.path.join(d, "ready." + idx), "w").close()
    while not os.path.exists(os.path.join(d, "go")): time.sleep(0.0005)
    err = io.StringIO()
    try:
        with contextlib.redirect_stderr(err): rc = m.main(["--verdict", os.path.join(d, "mig"), os.path.join(d, "vol", "verdict")])
    except SystemExit as e: rc = e.code if isinstance(e.code, int) else 1
    except BaseException: rc = 99; err.write(traceback.format_exc())
    open(os.path.join(d, "err." + idx), "w").write(err.getvalue()); os.rename(os.path.join(d, "err." + idx), os.path.join(d, "done." + idx)); open(os.path.join(d, "rct." + idx), "w").write(str(rc)); os.rename(os.path.join(d, "rct." + idx), os.path.join(d, "rc." + idx))
"""
_cc = [0]; _shipped = {}
def pol_build(edits):
    src = open(os.path.join(ctrl, "clickhouse/bootstrap/migration_policy.py"), encoding="utf-8").read(); t = src
    for old, new in edits:
        if t.count(old) != 1: raise SystemExit("concurrency case anchor occurs %d times: %r" % (t.count(old), old[:70]))
        t = t.replace(old, new)
    _cc[0] += 1; d = os.path.join(T, "cc%03d" % _cc[0]); os.makedirs(d + "/vol"); shutil.copytree(os.path.join(ctrl, "clickhouse/migrations"), d + "/mig")
    open(d + "/pol.py", "w", encoding="utf-8").write(t); open(d + "/probe.py", "w").write(PROBE)
    return d
def conc_round(edits, iters):
    """`iters` rounds of two policy runs released together over one verdict directory, a reader polling the verdict throughout; -> '' when every round was right, else why not.
    Two groups of two long-lived workers (4 processes, as wide as before) take the rounds alternately; a round is judged exactly as when each round had its own two processes."""
    base = pol_build(edits); pol = base + "/pol.py"; want = expect_verdict(pol, base + "/mig")
    dead = threading.Event()
    def group(g):
        mine = [i for i in range(iters) if i % 2 == g]; names = ["r%03d" % i for i in mine]
        ps = [subprocess.Popen(["python3", "-I", base + "/probe.py", pol, base, str(k)] + names, stdout=subprocess.DEVNULL, stderr=subprocess.PIPE, text=True) for k in (0, 1)]
        res = {}
        try:
            for i, nm in zip(mine, names):
                if dead.is_set(): return res
                d = os.path.join(base, nm); os.makedirs(d + "/vol"); os.symlink(base + "/mig", d + "/mig"); open(d + "/arm", "w").close()
                t0 = time.time()
                while not all(os.path.exists(d + "/ready.%d" % k) for k in (0, 1)) and time.time() - t0 < 30 and all(p.poll() is None for p in ps): time.sleep(0.001)
                seen_bad = []; stop = threading.Event()
                def reader():
                    while not stop.is_set():
                        try: tx = open(d + "/vol/verdict").read()
                        except FileNotFoundError: time.sleep(0.001); continue
                        if tx != want: seen_bad.append(tx[:40])
                        time.sleep(0.001)   # 1 ms poll: an in-place write is held open for 10 ms, so it is still seen; a spinning reader only burned CPU under the GIL
                th = threading.Thread(target=reader); th.start(); open(d + "/go", "w").close()
                t0 = time.time()
                while not all(os.path.exists(d + "/rc.%d" % k) for k in (0, 1)) and time.time() - t0 < 60 and not any(ps[k].poll() is not None and not os.path.exists(d + "/rc.%d" % k) for k in (0, 1)): time.sleep(0.001)
                stop.set(); th.join()
                try: rcs = [int(open(d + "/rc.%d" % k).read()) for k in (0, 1)]; errs = [open(d + "/done.%d" % k).read() for k in (0, 1)]
                except (OSError, ValueError): res[i] = "round %d: a policy worker did not finish the round (%r)" % (i, [p.poll() for p in ps]); dead.set(); return res
                if os.path.exists(d + "/overlap"): res[i] = "round %d: two policy runs inside the classify-and-write at once" % i
                elif seen_bad: res[i] = "round %d: a reader saw a verdict that is not the whole one (%r)" % (i, seen_bad[0])
                elif rcs != [0, 0]: res[i] = "round %d: exit codes %s (%r)" % (i, rcs, (errs[0] + errs[1])[:120])
                elif not os.path.exists(d + "/vol/verdict") or open(d + "/vol/verdict").read() != want: res[i] = "round %d: the final verdict is not the expected one" % i
                elif os.path.exists(d + "/vol/verdict.tmp"): res[i] = "round %d: a .tmp was left behind" % i
                if i in res: dead.set(); return res   # a mutant run stops at its first failing round
            return res
        finally:
            for p in ps:
                if p.poll() is None: p.kill()
                p.communicate()
    with ThreadPoolExecutor(2) as ex:
        out = {}
        for r in ex.map(group, (0, 1)): out.update(r)
    return out[min(out)] if out else ""
def conc_lockheld(edits):
    """a LIVE holder owns the lock: the policy must refuse (exit 2, P-LOCK naming the lock file) within the wait, and leave the earlier verdict as it was"""
    d = pol_build(edits); pol = d + "/pol.py"; vf = d + "/vol/verdict"; open(vf, "w").write("the earlier verdict\n")
    fd = os.open(vf + ".lock", os.O_RDWR | os.O_CREAT, 0o600); fcntl.flock(fd, fcntl.LOCK_EX)
    try: r = subprocess.run(["python3", "-I", pol, "--verdict", d + "/mig", vf], capture_output=True, text=True, timeout=60, env={"PATH": os.environ["PATH"], "MIGRATION_POLICY_LOCK_WAIT": "0.3"})
    finally: os.close(fd)
    return r.returncode == 2 and "REFUSE: policy: P-LOCK: another policy run holds " + vf + ".lock" in r.stderr and open(vf).read() == "the earlier verdict\n" and not os.path.exists(vf + ".tmp"), r
def conc_stale(edits):
    """a lock FILE left by a process that died holding it (SIGKILL) is not a lock: the next run takes it and writes the verdict"""
    d = pol_build(edits); pol = d + "/pol.py"; vf = d + "/vol/verdict"
    code = "import fcntl, os, sys, time\nfd = os.open(sys.argv[1], os.O_RDWR | os.O_CREAT, 0o600); fcntl.flock(fd, fcntl.LOCK_EX); os.write(fd, b'%d\\n' % os.getpid()); print('held', flush=True); time.sleep(600)\n"
    h = subprocess.Popen(["python3", "-I", "-c", code, vf + ".lock"], stdout=subprocess.PIPE, text=True); h.stdout.readline(); h.send_signal(signal.SIGKILL); h.wait()
    r = subprocess.run(["python3", "-I", pol, "--verdict", d + "/mig", vf], capture_output=True, text=True, timeout=60, env={"PATH": os.environ["PATH"], "MIGRATION_POLICY_LOCK_WAIT": "5"})
    return r.returncode == 0 and os.path.exists(vf) and open(vf).read() == expect_verdict(pol, d + "/mig"), r
def conc_case(name, kind, edits, iters=200):
    global ok, bad, would
    if COUNT_ONLY: would += 1; return
    if kind == "round":
        # the shipped policy under these rounds is the same run for every round case: judged once, each case that needs it reuses the verdict
        if iters not in _shipped: _shipped[iters] = conc_round([], iters)
        w0 = _shipped[iters]
        if w0: print("FAIL concurrency case %r: the shipped policy did not do the required thing (%s)" % (name, w0)); bad += 1; return
        _ok0 = ok
        if conc_round(edits, iters): ok += 1
        else: print("FAIL concurrency case %r: the edited policy still did the right thing in %d rounds (the mutant SURVIVED)" % (name, iters)); bad += 1
        if ok > _ok0: print("MUTATION-RED: concurrency %s" % name[:60])
        return
    f = conc_lockheld if kind == "held" else conc_stale
    r0, x0 = f([])
    if not r0: print("FAIL concurrency case %r: the shipped policy did not do the required thing (rc=%s %r)" % (name, x0.returncode, x0.stderr[:160])); bad += 1; return
    _ok1 = ok
    r1, _ = f(edits)
    if not r1: ok += 1
    else: print("FAIL concurrency case %r: the edited policy still did the right thing (the mutant SURVIVED)" % name); bad += 1
    if ok > _ok1: print("MUTATION-RED: concurrency %s" % name[:60])
NOLOCK = [("        if want: lk = take_lock(argv[2])\n", "        pass\n")]
INPLACE = [('            tmp = write_temp(argv[2], verdict_text(digests, names, facts["statements"]))\n', '            tmp = argv[2]; open(tmp, "w", encoding="utf-8").write(verdict_text(digests, names, facts["statements"]))\n')]
EXCLLOCK = [("os.open(lp, os.O_RDWR | os.O_CREAT, 0o600)", "os.open(lp, os.O_RDWR | os.O_CREAT | os.O_EXCL, 0o600)")]
CONC_CASES = [
 ("policy: two runs released together 200 times never share the classify-and-write, each exits 0 and the verdict is the whole expected one (the lock is what serializes them)", "round", NOLOCK),
 ("policy: a reader polling during those 200 rounds never sees a verdict that is not the whole one (it is renamed into place, never written in place)", "round", INPLACE),
 ("policy: a LIVE lock holder makes the second run refuse within the wait (exit 2, P-LOCK naming the lock file) and leave the earlier verdict as it was", "held", NOLOCK),
 ("policy: a lock left by a run that died (SIGKILL) is not a lock: the next run takes it and writes the verdict", "stale", EXCLLOCK),
]
if not DUMP:
    for mc in MUTCASES: mut_case(*mc)
    mut_selfcheck()
    exit_case("exit: the control directory is clean (rc 0)", 0, None, "")
    exit_case("exit: a finding is rc 1", 1, put_bytes("0005_x.sql", b"DROP TABLE app.events;\n"), "REFUSE: statements:")
    exit_case("exit: undecodable bytes are rc 2", 2, put_bytes("0005_x.sql", b"ALTER TABLE app.events ADD COLUMN z String COMMENT '\xff\xfe';\n"), "P-SELF")
    exit_case("exit: an empty migration file is rc 2", 2, put_bytes("0005_x.sql", b""), "P-SELF")
    exit_case("exit: a comment-only migration file is rc 2", 2, put_bytes("0005_x.sql", b"-- nothing\n"), "P-SELF")
    exit_case("exit: a directory with zero migrations is rc 2", 2, rm_all, "P-SELF")
    exit_case("exit: a *.sql that is a directory is rc 2", 2, sql_dir, "P-SELF")
    for rc_ in RN_CASES: rn_case(rc_[0], rc_[1], rc_[2], rc_[3], rc_[4], rc_[5], **rc_[6])
    rn_selfcheck()
    for cc in CLI_CASES: cli_case(*cc)
    flush()   # every deferred report, in call order, BEFORE the timing-sensitive concurrency cases run alone
    for cc in CONC_CASES: conc_case(*cc)
    cli_selfcheck()
    flush()
# the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as this run reported, itself included
if COUNT_ONLY: would += 1
else:
    hp = subprocess.run(["bash", SELF], capture_output=True, text=True, env=dict(os.environ, SELFTEST_COUNT_ONLY="1"))
    hm = re.search(r"^would run: (\d+) ok$", hp.stdout, re.M)
    if hm and int(hm.group(1)) == ok + bad + 1: ok += 1; print("PASS selftest-count: the count hook equals this run, every case reported once")
    else: bad += 1; print("FAIL selftest-count: hook says %r, this run reported %d" % (hm.group(1) if hm else None, ok + bad))
if COUNT_ONLY: print("would run: %d ok" % would); sys.exit(0)
print("%d ok, %d failed" % (ok, bad)); sys.exit(1 if bad else 0)
PY
rc=$?
# END-OF-RUN ASSERTION: the trap that removes the temp dir only fires if this shell is still alive when the suite ends (an `exec` of the
# interpreter used to replace the shell and leaked one directory per run, two with the hook-check re-run). Remove it here and fail loudly if it is still there.
rm -rf "$T"; trap - EXIT
if [ -e "$T" ]; then echo "FAIL [TMP] the suite's temp dir $T was not removed" >&2; rc=1; fi
exit "$rc"
