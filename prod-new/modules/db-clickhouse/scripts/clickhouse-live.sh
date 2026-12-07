#!/usr/bin/env bash
# clickhouse-live.sh - NEEDS DOCKER. Brings up its OWN compose project (unique name, memory-limited services), bootstraps, and probes the
# RUNNING server: every row of clickhouse/conf/settings.table is read back (system.server_settings, system.merge_tree_settings,
# system.settings_profile_elements, port probes, behaviour probes), every grant (system.grants, system.role_grants, system.users), the denied
# statements, the plan gate (gates/plan_check.py), the BACKUP -> RESTORE drill (counts + sipHash64 checksum), two migrators at once, a
# migration failing halfway, the metrics contract (required-metrics.txt against the real scrape) and the Prometheus targets. Then it tears
# down ONLY its own project. Not run in CI. Usage: clickhouse-live.sh [--keep-failed-mutant-dir DIR]  (CHMUT_DIR=<copy of clickhouse/> runs a mutated copy)
# shellcheck disable=SC2015,SC2002,SC2016  # style/info only: `A && ok || bad` chains whose bad branch only counts, a cat of a log, literal quotes in remote bash -c
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
U=${CHMUT_DIR:-$(cd "$HERE/.." && pwd)/clickhouse}
PROJ=chlive$$x$(date +%s | tail -c 5)
W=$(mktemp -d "${TMPDIR:-/tmp}/chlive.XXXXXX")
export CLICKHOUSE_SECRETS_DIR=$W/sec BACKUP_HOST_DIR=$W/bk CLICKHOUSE_PROJECT=$PROJ
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); echo "PASS $*"; }
bad() { FAIL=$((FAIL+1)); echo "FAIL $*"; }
chk() { local msg=$1; shift; if "$@" >/dev/null 2>&1; then ok "$msg"; else bad "$msg"; fi; }
DC() { bash "$U/bootstrap/dc.sh" "$@"; }
ADM() { DC exec -T clickhouse bash /bootstrap/sql.sh ch_admin "$@" </dev/null; }
RUNQ() { local a=$1; shift; DC run --rm -T --entrypoint bash bootstrap /bootstrap/sql.sh "$a" "$@" </dev/null; }
dump_state() { echo "--- compose ps"; DC ps -a 2>&1 | tail -8; echo "--- server log tail"; DC logs --tail 25 clickhouse 2>&1 | tail -25; }
cleanup() {
  DC --obs down -v --remove-orphans >/dev/null 2>&1 || true
  case $W in */chlive.*) rm -rf -- "$W";; esac
  left=$(docker ps -a --filter "name=$PROJ" --format '{{.Names}}' | wc -l | tr -d ' ')
  [ "$left" = 0 ] && echo "teardown: no container of $PROJ left" || echo "teardown: $left container(s) of $PROJ left"
  echo "$PASS PASS, $FAIL FAIL"
}
trap cleanup EXIT
mkdir -p "$BACKUP_HOST_DIR"
bash "$U/bootstrap/tls-init.sh" "$CLICKHOUSE_SECRETS_DIR" || { echo "FAIL tls-init"; exit 1; }
if DC up -d --wait clickhouse >"$W/up.log" 2>&1; then ok "server healthy over verified TLS"; else bad "server did not become healthy"; cat "$W/up.log" | tail -5; dump_state; exit 1; fi
if DC run --rm -T bootstrap >"$W/boot.log" 2>&1 </dev/null && grep -q 'migrate: 4 applied' "$W/boot.log"; then ok "bootstrap: roles + 4 migrations applied"; else bad "bootstrap failed"; tail -5 "$W/boot.log"; dump_state; exit 1; fi
chk "re-running the bootstrap is idempotent (roles replaced, nothing to apply)" bash -c "cd '$U' && bash bootstrap/dc.sh run --rm -T bootstrap </dev/null 2>&1 | grep -q 'migrate: 0 applied, 4 total'"

# ---------- read back settings.table from the running server ----------
ADM -q "SELECT 'server', name, value FROM system.server_settings WHERE name IN ('max_connections','max_concurrent_queries','max_server_memory_usage_to_ram_ratio') UNION ALL SELECT 'mergetree', name, value FROM system.merge_tree_settings WHERE name IN ('parts_to_delay_insert','parts_to_throw_insert') UNION ALL SELECT 'profile', profile_name || '.' || setting_name, value || if(writability = 'CONST', ',CONST', '') FROM system.settings_profile_elements WHERE profile_name != '' FORMAT TSV" >"$W/live.tsv" 2>"$W/live.err" || { bad "settings read-back query"; cat "$W/live.err"; }
DC exec -T clickhouse bash -c 'for p in 9000 8123 9004 9005 9009 9440 8443 9363; do if (exec 3<>/dev/tcp/127.0.0.1/$p) 2>/dev/null; then echo "$p open"; else echo "$p closed"; fi; done' </dev/null >"$W/ports.txt" 2>/dev/null
# behaviour probes for the flag rows: a passwordless / plaintext-password account must be refused by the server
{ ADM -q "CREATE USER zz_np NOT IDENTIFIED" >/dev/null 2>&1 && echo "allow_no_password 1" || echo "allow_no_password 0"
  ADM -q "CREATE USER zz_pp IDENTIFIED WITH plaintext_password BY 'x'" >/dev/null 2>&1 && echo "allow_plaintext_password 1" || echo "allow_plaintext_password 0"
  ADM -q "CREATE USER zz_ni" >/dev/null 2>&1 && echo "allow_implicit_no_password 1" || echo "allow_implicit_no_password 0"; } >"$W/flags.txt"
ADM -q "DROP USER IF EXISTS zz_np, zz_pp, zz_ni" >/dev/null 2>&1
python3 -I - "$U/conf/settings.table" "$W" <<'PY' >"$W/readback.txt"
import sys
tbl, w = sys.argv[1], sys.argv[2]
live = {}
for l in open(w + "/live.tsv"):
    p = l.rstrip("\n").split("\t")
    if len(p) == 3: live[(p[0], p[1])] = p[2]
ports = {int(l.split()[0]): l.split()[1] for l in open(w + "/ports.txt") if l.strip()}
flags = dict(l.split() for l in open(w + "/flags.txt") if l.strip())
for l in open(tbl):
    if not l.strip() or l.startswith("#"): continue
    k, n, v = l.rstrip("\n").split("\t")
    if k in ("server", "mergetree", "profile"): got = live.get((k, n))
    elif k == "port-open": got = v if ports.get(int(v)) == "open" else ports.get(int(v))
    elif k == "port-closed": got = v if ports.get(int(v)) == "closed" else ports.get(int(v))
    elif k == "flag": got = flags.get(n)
    else: got = None
    # port-open/closed rows compare the port number as the "value" when the probe agrees
    print(("PASS" if got == v else "FAIL") + " setting %s %s = %s (live: %s)" % (k, n, v, got))
PY
while IFS= read -r l; do case $l in PASS*) PASS=$((PASS+1));; *) FAIL=$((FAIL+1));; esac; echo "$l"; done <"$W/readback.txt"
chk "metrics port 9363 is the only other plaintext listener" grep -q '^9363 open' "$W/ports.txt"

# ---------- accounts and grants ----------
ADM -q "SELECT name, storage, auth_type FROM system.users ORDER BY name FORMAT TSV" >"$W/users.tsv"
ADM -q "SELECT coalesce(role_name, ''), access_type, coalesce(database, ''), coalesce(table, ''), grant_option FROM system.grants WHERE role_name != '' ORDER BY 1,2,3,4 FORMAT TSV" >"$W/grants.tsv"
ADM -q "SELECT user_name, granted_role_name FROM system.role_grants ORDER BY 1 FORMAT TSV" >"$W/rolegrants.tsv"
python3 -I - "$U/bootstrap/10-roles.sql" "$W" <<'PY' >"$W/grantcheck.txt"
import re, sys
sql = open(sys.argv[1]).read(); w = sys.argv[2]
sql = "\n".join(l for l in sql.splitlines() if not l.lstrip().startswith("--"))
exp = set()
for m in re.finditer(r"GRANT\s+([^;]+?)\s+ON\s+(\S+)\s+TO\s+(r_\w+)\s*;", sql, re.I):
    privs, tgt, role = m.groups()
    for p in [x.strip() for x in privs.split(",")]:
        db, _, tb = tgt.partition(".")
        if tgt.lower() == "disk": exp.add((role, p.upper(), "", ""))
        else: exp.add((role, p.upper(), db, "" if tb == "*" else tb))
live = set(); wide = []
for l in open(w + "/grants.tsv"):
    r, a, d, t, go = l.rstrip("\n").split("\t")
    live.add((r, a, d.replace("\\N", ""), t.replace("\\N", "")))
    if go == "1": wide.append((r, a))
print(("PASS" if live == exp else "FAIL") + " grants read back from system.grants equal the grants in 10-roles.sql (%d rows; missing %s extra %s)" % (len(exp), sorted(exp - live)[:3], sorted(live - exp)[:3]))
pinned = {("r_app_ro", "SELECT", "app", ""), ("r_app_rw", "SELECT", "app", ""), ("r_app_rw", "INSERT", "app", ""), ("r_backup", "BACKUP", "app", ""), ("r_backup", "WRITE", "", "")}
got = {g for g in live if g[0] in ("r_app_ro", "r_app_rw", "r_backup")}
print(("PASS" if got == pinned else "FAIL") + " app_ro/app_rw/backup grants equal the PINNED set in this script (independent of the SQL file): %s" % sorted(got ^ pinned))
print(("PASS" if not wide else "FAIL") + " no role holds a grant option %s" % wide[:3])
users = {l.split("\t")[0]: l.split("\t")[1:] for l in open(w + "/users.tsv")}
want = {"ch_admin", "app_migrator", "app_ledger", "app_rw", "app_ro", "monitor", "backup"}
print(("PASS" if set(users) == want else "FAIL") + " accounts are exactly %s (no default, no extra): %s" % (sorted(want), sorted(users)))
print(("PASS" if all("no_password" not in v[1] and "plaintext" not in v[1] for v in users.values()) else "FAIL") + " no account without a password or with a plaintext one")
rg = {tuple(l.rstrip("\n").split("\t")) for l in open(w + "/rolegrants.tsv")}
wantrg = {("app_migrator", "r_migrator"), ("app_ledger", "r_ledger"), ("app_rw", "r_app_rw"), ("app_ro", "r_app_ro"), ("monitor", "r_monitor"), ("backup", "r_backup")}
print(("PASS" if rg == wantrg else "FAIL") + " each account holds exactly its own role: %s" % sorted(rg ^ wantrg))
PY
while IFS= read -r l; do case $l in PASS*) PASS=$((PASS+1));; *) FAIL=$((FAIL+1));; esac; echo "$l"; done <"$W/grantcheck.txt"

# ---------- denied statements ----------
denied() { local msg=$1 acct=$2 q=$3; if RUNQ "$acct" -q "$q" >"$W/d.out" 2>&1; then bad "$msg (the statement SUCCEEDED)"; else ok "$msg"; fi; }
denied "app_ro cannot INSERT (readonly profile)" app_ro "INSERT INTO app.events (tenant_id, event_type, event_time, event_id, user_id, session_id, amount) VALUES (1, 'x', now(), 1, 1, 's', 1)"
denied "app_ro cannot raise its memory cap (CONST/MAX)" app_ro "SELECT 1 SETTINGS max_memory_usage = 99999999999"
denied "app_rw cannot CREATE TABLE" app_rw "CREATE TABLE app.zz (x UInt8) ENGINE = Memory"
denied "app_rw cannot read the ledger" app_rw "SELECT count() FROM app_meta.schema_migrations"
denied "app_migrator cannot DROP a table" app_migrator "DROP TABLE app.events_hourly_mv"
denied "app_migrator cannot touch the ledger (INSERT)" app_migrator "INSERT INTO app_meta.schema_migrations (version, name, checksum, state) VALUES (99, 'x', 'y', 'applied')"
denied "app_migrator cannot drop the ledger" app_migrator "DROP TABLE app_meta.schema_migrations"
denied "app_ledger cannot create tables in app" app_ledger "CREATE TABLE app.zz (x UInt8) ENGINE = Memory"
denied "app_ledger cannot rewrite the ledger (ALTER ... DELETE)" app_ledger "ALTER TABLE app_meta.schema_migrations DELETE WHERE version = 1"
denied "monitor cannot read application data" monitor "SELECT count() FROM app.events"
denied "backup cannot read application data (BACKUP privilege only)" backup "SELECT count() FROM app.events"
denied "backup cannot create users" backup "CREATE USER zz_x IDENTIFIED WITH sha256_hash BY 'aa'"
chk "monitor reads system.parts" RUNQ monitor -q "SELECT count() FROM system.parts"
# the loopback-only admin is not reachable from another container on the compose network (the password is right; the network is not)
if docker run --rm --name "$PROJ-adm" --memory 512m --cpus 1 --network "${PROJ}_default" -v "$CLICKHOUSE_SECRETS_DIR:/s:ro" --entrypoint bash clickhouse/clickhouse-server:26.8.45.6 -c 'printf "<config><user>ch_admin</user><password>%s</password></config>" "$(cat /s/ch_admin_password)" >/tmp/c.xml; clickhouse-client -C /tmp/c.xml --host clickhouse --port 9440 --secure --accept-invalid-certificate -q "SELECT 1"' >"$W/adm.out" 2>&1 </dev/null; then bad "ch_admin logged in from another container"; else ok "ch_admin is refused from another container (networks = 127.0.0.1)"; fi
docker rm -f "$PROJ-adm" >/dev/null 2>&1

# ---------- TLS from the host ----------
PORT=$(DC port clickhouse 8443 2>/dev/null | head -1 | sed 's/.*://')
printf 'user = "monitor:%s"\n' "$(cat "$CLICKHOUSE_SECRETS_DIR/ch_monitor_password")" >"$W/curl.cfg"; chmod 600 "$W/curl.cfg"
chk "HTTPS with the module CA answers" curl -fsS --cacert "$CLICKHOUSE_SECRETS_DIR/ch_ca" -K "$W/curl.cfg" "https://localhost:$PORT/?query=SELECT%201"
chk_neg() { local msg=$1; shift; if "$@" >/dev/null 2>&1; then bad "$msg"; else ok "$msg"; fi; }
chk_neg "HTTPS without the CA is refused (certificate verified)" curl -fsS -K "$W/curl.cfg" "https://localhost:$PORT/?query=SELECT%201"
chk_neg "plain HTTP on the TLS port is refused" curl -fsS --max-time 5 -K "$W/curl.cfg" "http://localhost:$PORT/?query=SELECT%201"
chk_neg "TLS 1.1 is refused (disableProtocols)" curl -fsS --max-time 5 --tls-max 1.1 --cacert "$CLICKHOUSE_SECRETS_DIR/ch_ca" -K "$W/curl.cfg" "https://localhost:$PORT/?query=SELECT%201"

# ---------- plan gate: seed, merge, EXPLAIN ----------
RUNQ app_rw -q "INSERT INTO app.events (tenant_id, event_type, event_time, event_id, user_id, session_id, amount, country) SELECT number % 20, ['view','click','buy','refund'][1 + number % 4], toDateTime('2026-01-01 00:00:00', 'UTC') + (number * 13) % 7776000, number, intHash64(number) % 50000, concat('s', toString(intHash64(number) % 300000)), (number % 1000) / 10, 'US' FROM numbers(600000)" >"$W/seed.out" 2>&1 && ok "seeded 600000 rows as app_rw" || { bad "seed"; tail -3 "$W/seed.out"; }
ADM -q "OPTIMIZE TABLE app.events FINAL" >/dev/null 2>&1; ADM -q "OPTIMIZE TABLE app.events_hourly FINAL" >/dev/null 2>&1
ADM -q "SELECT (SELECT count() FROM app.events), (SELECT sum(events) FROM app.events_hourly) FORMAT TSV" >"$W/cnt.tsv"
chk "the materialized view rolled up every inserted row (events = sum(events_hourly))" python3 -I -c "import sys; a,b=open(sys.argv[1]).read().split(); sys.exit(0 if a==b=='600000' else 1)" "$W/cnt.tsv"
python3 -I "$U/gates/plan_check.py" "$U/gates/expect" "$U/queries" "$U/gates/negative" -- bash "$U/bootstrap/dc.sh" run --rm -T --entrypoint bash bootstrap /bootstrap/sql.sh app_ro --format TSVRaw >"$W/plan.txt" 2>&1
prc=$?; while IFS= read -r l; do case $l in PASS*) PASS=$((PASS+1)); echo "$l";; FAIL*) FAIL=$((FAIL+1)); echo "$l";; esac; done <"$W/plan.txt"
[ $prc -eq 0 ] || { echo "plan gate exit $prc"; tail -3 "$W/plan.txt"; }

# ---------- backup -> restore drill ----------
if DC --profile backup run --rm -T backup drill1 >"$W/bk.out" 2>&1 </dev/null; then ok "BACKUP DATABASE app as the backup account"; else bad "backup"; tail -3 "$W/bk.out"; fi
ADM -q "RESTORE DATABASE app AS app_restore FROM Disk('backups', 'drill1.zip')" >"$W/rs.out" 2>&1 && ok "RESTORE DATABASE app AS app_restore" || { bad "restore"; tail -2 "$W/rs.out"; }
ADM -q "SELECT (SELECT count() FROM app.events), (SELECT count() FROM app_restore.events), (SELECT sum(sipHash64(event_id, user_id, session_id, amount, tenant_id, event_type, event_time)) FROM app.events), (SELECT sum(sipHash64(event_id, user_id, session_id, amount, tenant_id, event_type, event_time)) FROM app_restore.events) FORMAT TSV" >"$W/drill.tsv" 2>&1
chk "restore drill: row counts and sipHash64 checksum equal" python3 -I -c "import sys; a,b,c,d=open(sys.argv[1]).read().split(); sys.exit(0 if a==b and c==d and int(a)>0 else 1)" "$W/drill.tsv"
chk "the archive exists on the backup volume" test -s "$BACKUP_HOST_DIR/drill1.zip"
curl -fsS --cacert "$CLICKHOUSE_SECRETS_DIR/ch_ca" -K "$W/curl.cfg" "https://localhost:$PORT/metrics/backup" >"$W/bkmetric.txt" 2>&1
chk "backup freshness metric moved after the backup" python3 -I -c "import sys; d=dict(l.split() for l in open(sys.argv[1]) if l.strip()); sys.exit(0 if float(d['clickhouse_backup_last_success_timestamp_seconds'])>1.7e9 and d['clickhouse_backup_failed_total']=='0' else 1)" "$W/bkmetric.txt"
chk "a backup name that already exists is refused (no overwrite)" bash -c "! bash '$U/bootstrap/dc.sh' --profile backup run --rm -T backup drill1 </dev/null >/dev/null 2>&1"
ADM -q "DROP DATABASE app_restore" >/dev/null 2>&1

# ---------- migrations: lock, concurrency, a failure halfway ----------
mkdir -p "$W/mig"; cp "$U"/migrations/0*.sql "$W/mig/"
printf -- '-- ok\nCREATE TABLE IF NOT EXISTS app.t5 (x UInt8, d Date) ENGINE = MergeTree PARTITION BY toYYYYMM(d) ORDER BY x TTL d + INTERVAL 1 MONTH;\n' >"$W/mig/0005_t5.sql"
MIGRUN() { DC run --rm -T -v "$W/mig:/migrations-x:ro" -e MIGRATIONS_DIR=/migrations-x "$@" bootstrap </dev/null; }
ADM -q "CREATE TABLE app_meta.migration_lock (x UInt8) ENGINE = Memory COMMENT 'held by the live test'" >/dev/null 2>&1
MIGRUN -e MIGRATE_LOCK_WAIT=2 >"$W/lock.out" 2>&1; lrc=$?
if [ $lrc -eq 75 ] && grep -q 'lock: another migration is running' "$W/lock.out" && grep -q 'held by the live test' "$W/lock.out"; then ok "a held lock makes the migrator exit 75 and name the holder"; else bad "lock refusal (rc=$lrc)"; tail -2 "$W/lock.out"; fi
ADM -q "DROP TABLE app_meta.migration_lock" >/dev/null 2>&1
( MIGRUN -e MIGRATE_LOCK_WAIT=60 >"$W/ma.out" 2>&1; echo $? >"$W/ma.rc" ) & pa=$!
( MIGRUN -e MIGRATE_LOCK_WAIT=60 >"$W/mb.out" 2>&1; echo $? >"$W/mb.rc" ) & pb=$!
wait $pa $pb
ADM -q "SELECT count() FROM app_meta.schema_migrations WHERE version = 5 AND state = 'applied' FORMAT TSV" >"$W/m5.tsv"
if [ "$(cat "$W/ma.rc")" = 0 ] && [ "$(cat "$W/mb.rc")" = 0 ] && [ "$(tr -d '[:space:]' <"$W/m5.tsv")" = 1 ]; then ok "two migrators at once: both exit 0, migration 5 applied exactly once"; else bad "concurrent migrators (rc $(cat "$W/ma.rc") $(cat "$W/mb.rc"), applied $(cat "$W/m5.tsv"))"; fi
ADM -q "SELECT count() FROM system.tables WHERE database = 'app_meta' AND name = 'migration_lock' FORMAT TSV" >"$W/l0.tsv"
[ "$(tr -d '[:space:]' <"$W/l0.tsv")" = 0 ] && ok "the lock table is gone after both runs" || bad "lock table left behind"
printf -- '-- fails\nCREATE TABLE IF NOT EXISTS app.t6 (x NoSuchType) ENGINE = MergeTree ORDER BY x;\n' >"$W/mig/0006_bad.sql"
MIGRUN >"$W/fail.out" 2>&1; frc=$?
if [ $frc -ne 0 ] && grep -q 'failed: 0006_bad.sql' "$W/fail.out"; then ok "a migration failing halfway stops the runner"; else bad "failing migration was not refused"; tail -2 "$W/fail.out"; fi
MIGRUN >"$W/dirty.out" 2>&1; drc=$?
if [ $drc -ne 0 ] && grep -q 'DIRTY: 0006_bad' "$W/dirty.out"; then ok "the ledger is DIRTY: the next run refuses and says what to do"; else bad "dirty state not enforced"; tail -2 "$W/dirty.out"; fi
ADM -q "ALTER TABLE app_meta.schema_migrations DELETE WHERE version = 6 SETTINGS mutations_sync = 2" >/dev/null 2>&1
printf -- 'CREATE TABLE IF NOT EXISTS app.t6 (x UInt8, d Date) ENGINE = MergeTree PARTITION BY toYYYYMM(d) ORDER BY x TTL d + INTERVAL 1 MONTH;\n' >"$W/mig/0006_bad.sql"
MIGRUN >"$W/fixed.out" 2>&1 && grep -q 'applied 0006_bad.sql' "$W/fixed.out" && ok "after the operator resolves it, the fixed file applies" || bad "recovery after dirty"
printf -- 'CREATE TABLE IF NOT EXISTS app.t6 (x UInt8, d Date) ENGINE = MergeTree PARTITION BY toYYYYMM(d) ORDER BY x TTL d + INTERVAL 2 MONTH;\n' >"$W/mig/0006_bad.sql"
MIGRUN >"$W/chg.out" 2>&1 && bad "an edited applied migration was accepted" || { grep -q 'checksum: 0006_bad.sql changed' "$W/chg.out" && ok "an applied migration that was edited is refused (checksum)" || bad "checksum refusal text"; }
printf -- 'DROP TABLE app.t5;\n' >"$W/mig/0007_drop.sql"
MIGRUN >"$W/drop.out" 2>&1 && bad "a DROP migration was accepted" || { grep -q "statements: 0007_drop.sql" "$W/drop.out" && ok "a DROP migration is refused by the runner" || bad "drop refusal text"; }

# ---------- observability: the metrics contract against the real scrape, and Prometheus ----------
DC exec -T clickhouse bash -c 'exec 3<>/dev/tcp/127.0.0.1/9363; printf "GET /metrics HTTP/1.0\r\nHost: x\r\nUser-Agent: live\r\n\r\n" >&3; cat <&3' </dev/null >"$W/scrape.txt" 2>/dev/null
curl -fsS --cacert "$CLICKHOUSE_SECRETS_DIR/ch_ca" -K "$W/curl.cfg" "https://localhost:$PORT/metrics/backup" >>"$W/scrape.txt" 2>/dev/null
python3 -I - "$U/observability/required-metrics.txt" "$W/scrape.txt" <<'PY' >"$W/metrics.txt"
import re, sys
req = [l.split("#")[0].split()[0] for l in open(sys.argv[1]) if l.strip() and not l.startswith("#")]
have = set(re.findall(r"^([A-Za-z_][A-Za-z0-9_]*)(?:\{[^}]*\})? ", open(sys.argv[2]).read(), re.M))
for m in req:
    if m == "up": continue
    print(("PASS" if m in have else "FAIL") + " required metric %s is in the live scrape" % m)
PY
while IFS= read -r l; do case $l in PASS*) PASS=$((PASS+1));; *) FAIL=$((FAIL+1)); echo "$l";; esac; done <"$W/metrics.txt"
echo "metrics contract: $(grep -c '^PASS' "$W/metrics.txt") present, $(grep -c '^FAIL' "$W/metrics.txt") absent"
if DC --obs up -d prometheus >"$W/prom.log" 2>&1; then
  n=0; up=0
  while [ $n -lt 12 ]; do
    DC --obs exec -T prometheus wget -qO- http://localhost:9090/api/v1/targets </dev/null >"$W/targets.json" 2>/dev/null || true
    up=$(grep -o '"health":"up"' "$W/targets.json" 2>/dev/null | wc -l | tr -d ' ')
    [ "$up" -ge 2 ] && break; n=$((n+1)); sleep 3
  done
  if [ "$up" -ge 2 ]; then ok "Prometheus: both scrape targets are up (built-in endpoint + verified-TLS backup handler)"; else bad "Prometheus targets ($up up)"; tail -3 "$W/prom.log"; fi
else bad "overlay did not start"; tail -3 "$W/prom.log"; fi
[ $FAIL -eq 0 ] || dump_state | tail -12
[ $FAIL -eq 0 ]
