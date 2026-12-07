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
exec python3 -I - "$MOD" "$CHECK" "$T" "$MF" <<'PY'
import hashlib, os, shutil, subprocess, sys
MOD, CHECK, T, MF = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4] == "1"
C = "clickhouse/"
def tree_digest(root):
    h = hashlib.sha256()
    for dp, dn, fn in sorted(os.walk(root)):
        dn.sort()
        for f in sorted(fn):
            p = os.path.join(dp, f); h.update(p[len(root):].encode()); h.update(oct(os.lstat(p).st_mode).encode())
            if not os.path.islink(p): h.update(open(p, "rb").read())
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
def rename(a, b):
    def f(root): os.rename(os.path.join(root, a), os.path.join(root, b))
    return f
def chmod(rel, mode):
    def f(root): os.chmod(os.path.join(root, rel), mode)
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
 ("extra volume mount", "HARDENING", sub(CO, "      - ./migrations:/migrations:ro\n", "      - ./migrations:/migrations:ro\n      - /var/run/docker.sock:/var/run/docker.sock\n")),
 ("conf mounted writable", "HARDENING", sub(CO, "10-hardening.xml:ro", "10-hardening.xml")),
 ("healthcheck without TLS verification", "HARDENING", sub(C + "bootstrap/healthcheck.sh", "verificationMode>strict", "verificationMode>none")),
 ("restart policy", "HARDENING", sub(CO, "    restart: \"no\"", "    restart: always")),
 ("plaintext-ish port published to all interfaces", "PORTS", sub(CO, '"127.0.0.1:${CLICKHOUSE_HTTPS_PORT:-}:8443"', '"0.0.0.0:${CLICKHOUSE_HTTPS_PORT:-}:8443"')),
 ("flow-style ports with a plaintext port", "PORTS", sub(CO, '    ports:\n      - "127.0.0.1:${CLICKHOUSE_NATIVE_PORT:-}:9440"\n      - "127.0.0.1:${CLICKHOUSE_HTTPS_PORT:-}:8443"', '    ports: ["8123:8123"]')),
 ("password in environment", "SECRETS", sub(CO, "      HOME: /tmp\n    tmpfs: [\"/tmp\", \"/var/log", "      HOME: /tmp\n      CLICKHOUSE_PASSWORD: hunter22x\n    tmpfs: [\"/tmp\", \"/var/log")),
 ("password assignment in a script", "SECRETS", append(DC, "DB_PASS" + "WORD=abc" + "def123456")),
 ("credentialed URL in the client doc", "SECRETS", append(C + "CLIENT.md", "clickhouse://app_rw:realsecret99@host:9440/app")),
 ("example secret world-readable", "SECRETS", chmod(C + "secrets/ch_app_ro_password.example", 0o644)),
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
 ("migrator may touch the ledger database", "ROLE", sub(RS, "ALTER TTL, SELECT, INSERT ON app.* TO r_migrator;", "ALTER TTL, SELECT, INSERT ON app_meta.* TO r_migrator;")),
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
 ("alert without a runbook annotation", "ALERT-TEST", sub(C + "observability/alerts/clickhouse.rules.yml", '          runbook: "clickhouse/observability/RUNBOOK.md#clickhousedown"\n', "")),
 ("runbook anchor broken", "RUNBOOK", sub(C + "observability/RUNBOOK.md", "## clickhousedisklow", "## disk")),
 ("README loses the licence", "RUNBOOK", sub(C + "README.md", "Apache-2.0", "open source", True)),
 ("manifest id changed", "MODULE-JSON", sub("module.json", '"id": "db-clickhouse"', '"id": "db-other"')),
 ("repo.yaml without this unit", "REPO-YAML", write("repo.yaml", "units:\n  - { id: \"x\", kind: \"database\", language: \"mysql\", path: \"x\" }\n")),
]
roots = []
ok = bad = 0
def copy(i):
    r = os.path.join(T, "m%03d" % i); os.makedirs(r)
    shutil.copytree(os.path.join(MOD, "clickhouse"), r + "/clickhouse", ignore=shutil.ignore_patterns("__pycache__"), symlinks=True)
    shutil.copytree(os.path.join(MOD, "scripts"), r + "/scripts", ignore=shutil.ignore_patterns("__pycache__"))
    if MF: shutil.copy(os.path.join(MOD, "module.json"), r + "/module.json")
    return r
ctrl = copy(0); roots.append((ctrl, None, None))
for i, (name, rule, fn) in enumerate(MUT, 1):
    if rule == "MODULE-JSON" and not MF: continue
    r = copy(i); before = tree_digest(r)
    try: fn(r)
    except SystemExit as e: print("FAIL mutation %r: %s" % (name, e)); bad += 1; continue
    if tree_digest(r) == before: print("FAIL mutation %r changed nothing (vacuous)" % name); bad += 1; continue
    roots.append((r, rule, name))
batch = os.path.join(T, "batch.txt")
open(batch, "w").write("".join("%s\t%d\t\n" % (r, 1 if MF else 0) for r, _, _ in roots))
out = subprocess.run(["bash", CHECK, "--batch", batch], capture_output=True, text=True).stdout
res = {}; cur = None
for ln in out.splitlines():
    if ln.startswith("### "): cur = ln[4:].rsplit(" ", 1)[0]; res[cur] = [ln.rsplit(" ", 1)[1], []]
    elif cur: res[cur][1].append(ln)
for r, rule, name in roots:
    rc, lines = res.get(r, ["?", []])
    if rule is None:
        if rc == "0" and "FAIL 0" in lines: ok += 1
        else: print("FAIL control is not green (rc %s): %s" % (rc, [l for l in lines if l.startswith("FAIL ")][:6])); bad += 1
    elif any(l.startswith("FAIL " + rule + ":") for l in lines) and rc == "1": ok += 1
    else: print("FAIL %r: rule %s did not go RED (rc %s, got %s)" % (name, rule, rc, sorted({l.split(":")[0] for l in lines if l.startswith("FAIL ") and l != "FAIL 0"}))); bad += 1
print("%d ok, %d failed" % (ok, bad)); sys.exit(1 if bad else 0)
PY
