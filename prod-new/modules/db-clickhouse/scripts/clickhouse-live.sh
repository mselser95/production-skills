#!/usr/bin/env bash
# clickhouse-live.sh - NEEDS DOCKER. Brings up its OWN compose project (unique name, memory-limited services), bootstraps, and probes the
# RUNNING server: every row of clickhouse/conf/settings.table is read back (system.server_settings, system.merge_tree_settings,
# system.settings_profile_elements, port probes, behaviour probes), every grant (system.grants, system.role_grants, system.users), the denied
# statements, the plan gate (gates/plan_check.py), the BACKUP -> RESTORE drill (counts + sipHash64 checksum), two migrators at once, a
# migration failing halfway, the metrics contract (required-metrics.txt against the real scrape) and the Prometheus targets. Then it tears
# down ONLY its own project. Not run in CI. Usage: clickhouse-live.sh [--keep-failed-mutant-dir DIR]  (CHMUT_DIR=<copy of clickhouse/> runs a mutated copy)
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
exec > >(tee "$W/stdout.log") 2>&1
bash "$U/bootstrap/tls-init.sh" "$CLICKHOUSE_SECRETS_DIR" || { echo "FAIL tls-init"; exit 1; }
# two accounts log in with a password made of & < > ' \ $ " and a space (xml escaping in the client config, the hash on stdin)
WEIRD="a&b<c>'d\\e\$f g\"h"
for a in app_rw migrator; do chmod u+w "$CLICKHOUSE_SECRETS_DIR/ch_${a}_password"; printf '%s' "$WEIRD" >"$CLICKHOUSE_SECRETS_DIR/ch_${a}_password"; chmod 0400 "$CLICKHOUSE_SECRETS_DIR/ch_${a}_password"; done
if DC up -d --wait clickhouse >"$W/up.log" 2>&1; then ok "server healthy over verified TLS"; else bad "server did not become healthy"; tail -5 "$W/up.log"; dump_state; exit 1; fi
if DC run --rm -T bootstrap >"$W/boot.log" 2>&1 </dev/null && grep -q 'migrate: 4 applied' "$W/boot.log"; then ok "bootstrap: roles + 4 migrations applied"; else bad "bootstrap failed"; tail -5 "$W/boot.log"; dump_state; exit 1; fi
chk "re-running the bootstrap is idempotent (roles replaced, nothing to apply)" bash -c "cd '$U' && o=\$(bash bootstrap/dc.sh run --rm -T bootstrap </dev/null 2>&1); grep -q 'migrate: 0 applied, 4 total' <<<\"\$o\""

# ---------- read back settings.table from the running server ----------
ADM -q "SELECT 'server', name, value FROM system.server_settings WHERE name IN ('max_connections','max_concurrent_queries','max_server_memory_usage_to_ram_ratio') UNION ALL SELECT 'mergetree', name, value FROM system.merge_tree_settings WHERE name IN ('parts_to_delay_insert','parts_to_throw_insert') UNION ALL SELECT 'profile', profile_name || '.' || setting_name, value || if(min IS NOT NULL, ';min=' || min, '') || if(max IS NOT NULL, ';max=' || max, '') || multiIf(writability = 'CONST', ';const', writability = 'CHANGEABLE_IN_READONLY', ';changeable_in_readonly', writability = 'WRITABLE', ';writable', '') FROM system.settings_profile_elements WHERE profile_name != '' AND setting_name != '' FORMAT TSV" >"$W/live.tsv" 2>"$W/live.err" || { bad "settings read-back query"; cat "$W/live.err"; }
ADM -q "SELECT q.name, l.duration, l.max_queries, l.max_errors, l.max_read_rows, l.max_execution_time, arrayStringConcat(q.apply_to_list, ',') FROM system.quotas AS q LEFT JOIN system.quota_limits AS l ON l.quota_name = q.name FORMAT TSV" >"$W/quotas.tsv" 2>"$W/quotas.err" || { bad "quota read-back query"; cat "$W/quotas.err"; }
# shellcheck disable=SC2016  # the script is for the remote bash -c, quoted on purpose
DC exec -T clickhouse bash -c 'for p in 9000 8123 9004 9005 9009 9440 8443 9363; do if (exec 3<>/dev/tcp/127.0.0.1/$p) 2>/dev/null; then echo "$p open"; else echo "$p closed"; fi; done' </dev/null >"$W/ports.txt" 2>/dev/null
# behaviour probes for the flag rows. A failed ADMIN login must be a hard failure, never a "flag is 0": prove the admin works first.
H64=$(printf 'a%.0s' $(seq 1 64))
if ! ADM -q "SELECT 1" >"$W/adm0.out" 2>&1; then bad "the admin account cannot log in (every probe below would be blind)"; cat "$W/adm0.out"; exit 1; fi
if ADM -q "CREATE USER zz_ok IDENTIFIED WITH sha256_hash BY '$H64'" >"$W/adm1.out" 2>&1; then ok "positive control: the admin can create an account with a password"; else bad "positive control failed"; cat "$W/adm1.out"; exit 1; fi
probe_flag() { local name=$1 q=$2 out; if out=$(ADM -q "$q" 2>&1); then echo "$name 1"; elif grep -q 'Code: ' <<<"$out" && ! grep -q 'AUTHENTICATION_FAILED' <<<"$out"; then echo "$name 0"; else echo "$name ERR"; fi; }
{ probe_flag allow_no_password "CREATE USER zz_np NOT IDENTIFIED"
  probe_flag allow_plaintext_password "CREATE USER zz_pp IDENTIFIED WITH plaintext_password BY 'x'"
  probe_flag allow_implicit_no_password "CREATE USER zz_ni"; } >"$W/flags.txt"
ADM -q "DROP USER IF EXISTS zz_ok, zz_np, zz_pp, zz_ni" >/dev/null 2>&1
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
    if k in ("quota", "schema"): continue
    print(("PASS" if got == v else "FAIL") + " setting %s %s = %s (live: %s)" % (k, n, v, got))
tab = [l.rstrip("\n").split("\t") for l in open(tbl) if l.strip() and not l.startswith("#")]
want_p = {}
for k, n, v in tab:
    if k == "profile": want_p.setdefault(n.split(".")[0], set()).add(n.split(".")[1])
live_p = {}
for (k, n), v in live.items():
    if k == "profile": live_p.setdefault(n.split(".")[0], set()).add(n.split(".")[1])
live_p.pop("readonly", None)   # the stock users.xml profile `readonly`: assigned to nobody
print(("PASS" if live_p == want_p else "FAIL") + " profiles and their settings are EXACTLY the table's (extra or missing: %s)" % {p: sorted(live_p.get(p, set()) ^ want_p.get(p, set())) for p in set(live_p) | set(want_p) if live_p.get(p) != want_p.get(p)})
def num(x): return str(int(float(x)))
lq = {}
for l in open(w + "/quotas.tsv"):
    p = l.rstrip("\n").split("\t")
    if len(p) != 7 or p[0] == "default": continue
    parts = [num(p[1])] + ["%s=%s" % (kk, num(vv)) for kk, vv in sorted((("queries", p[2]), ("errors", p[3]), ("read_rows", p[4]), ("execution_time", p[5]))) if vv not in ("\\N", "")] + ["to=" + p[6]]
    lq[p[0]] = ";".join(parts)
wq = {n: v for k, n, v in tab if k == "quota"}
print(("PASS" if lq == wq else "FAIL") + " quotas read back from system.quotas/quota_limits equal the table (live %s, table %s)" % (lq, wq))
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
A = "app"
pinned = set()
for pr in "CREATE TABLE|CREATE VIEW|ALTER ADD COLUMN|ALTER ADD INDEX|ALTER MATERIALIZE INDEX|ALTER ADD PROJECTION|ALTER MATERIALIZE PROJECTION|ALTER COMMENT COLUMN|SELECT|INSERT".split("|"): pinned.add(("r_migrator", pr, A, ""))
pinned |= {("r_ledger", "SHOW TABLES", "app_meta", "migration_lock"), ("r_ledger", "CREATE TABLE", "app_meta", "migration_lock"), ("r_ledger", "DROP TABLE", "app_meta", "migration_lock"),
           ("r_ledger", "SELECT", "app_meta", "schema_migrations"), ("r_ledger", "INSERT", "app_meta", "schema_migrations"), ("r_ledger", "SELECT", "system", "tables"),
           ("r_app_ro", "SELECT", A, ""), ("r_app_rw", "SELECT", A, ""), ("r_app_rw", "INSERT", A, ""), ("r_backup", "BACKUP", A, ""), ("r_backup", "WRITE", "", "")}
for t_ in "metrics events asynchronous_metrics parts merges mutations disks errors backups replicas".split(): pinned.add(("r_monitor", "SELECT", "system", t_))
got = set(live)
print(("PASS" if got == pinned else "FAIL") + " EVERY role's grants equal the PINNED set in this script, both directions (independent of the SQL file): %s" % sorted(got ^ pinned))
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
# a denial counts only when the SERVER answered with an error code: a failed login or a broken wrapper is not a denial
denied() { local msg=$1 acct=$2 q=$3
  if RUNQ "$acct" -q "$q" >"$W/d.out" 2>&1; then bad "$msg (the statement SUCCEEDED)"
  elif grep -q 'Code: ' "$W/d.out" && ! grep -q 'AUTHENTICATION_FAILED' "$W/d.out"; then ok "$msg"
  else bad "$msg (it failed, but not with a server error: $(tail -1 "$W/d.out" | cut -c1-100))"; fi; }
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
if RUNQ app_rw -q "INSERT INTO app.events (tenant_id, event_type, event_time, event_id, user_id, session_id, amount, country) SELECT number % 20, ['view','click','buy','refund'][1 + number % 4], toDateTime('2026-01-01 00:00:00', 'UTC') + (number * 13) % 7776000, number, intHash64(number) % 50000, concat('s', toString(intHash64(number) % 300000)), (number % 1000) / 10, 'US' FROM numbers(600000)" >"$W/seed.out" 2>&1; then ok "seeded 600000 rows as app_rw"; else bad "seed"; tail -3 "$W/seed.out"; fi
ADM -q "OPTIMIZE TABLE app.events FINAL" >/dev/null 2>&1; ADM -q "OPTIMIZE TABLE app.events_hourly FINAL" >/dev/null 2>&1
ADM -q "SELECT (SELECT count() FROM app.events), (SELECT sum(events) FROM app.events_hourly) FORMAT TSV" >"$W/cnt.tsv"
chk "the materialized view rolled up every inserted row (events = sum(events_hourly))" python3 -I -c "import sys; a,b=open(sys.argv[1]).read().split(); sys.exit(0 if a==b=='600000' else 1)" "$W/cnt.tsv"
python3 -I "$U/gates/plan_check.py" "$U/gates/expect" "$U/queries" "$U/gates/negative" -- bash "$U/bootstrap/dc.sh" run --rm -T --entrypoint bash bootstrap /bootstrap/sql.sh app_ro --format TSVRaw >"$W/plan.txt" 2>&1
prc=$?; while IFS= read -r l; do case $l in PASS*) PASS=$((PASS+1)); echo "$l";; FAIL*) FAIL=$((FAIL+1)); echo "$l";; esac; done <"$W/plan.txt"
[ $prc -eq 0 ] || { echo "plan gate exit $prc"; tail -3 "$W/plan.txt"; }

# ---------- backup -> restore drill ----------
if DC --profile backup run --rm -T backup drill1 >"$W/bk.out" 2>&1 </dev/null; then ok "BACKUP DATABASE app as the backup account"; else bad "backup"; tail -3 "$W/bk.out"; fi
if ADM -q "RESTORE DATABASE app AS app_restore FROM Disk('backups', 'drill1.zip')" >"$W/rs.out" 2>&1; then ok "RESTORE DATABASE app AS app_restore"; else bad "restore"; tail -2 "$W/rs.out"; fi
ADM -q "SELECT (SELECT count() FROM app.events), (SELECT count() FROM app_restore.events), (SELECT sum(sipHash64(event_id, user_id, session_id, amount, tenant_id, event_type, event_time)) FROM app.events), (SELECT sum(sipHash64(event_id, user_id, session_id, amount, tenant_id, event_type, event_time)) FROM app_restore.events) FORMAT TSV" >"$W/drill.tsv" 2>&1
chk "restore drill: row counts and sipHash64 checksum equal" python3 -I -c "import sys; a,b,c,d=open(sys.argv[1]).read().split(); sys.exit(0 if a==b and c==d and int(a)>0 else 1)" "$W/drill.tsv"
chk "the archive exists on the backup volume" test -s "$BACKUP_HOST_DIR/drill1.zip"
curl -fsS --cacert "$CLICKHOUSE_SECRETS_DIR/ch_ca" -K "$W/curl.cfg" "https://localhost:$PORT/metrics/backup" >"$W/bkmetric.txt" 2>&1
chk "backup freshness metric moved after the backup" python3 -I -c "import sys; d=dict(l.split() for l in open(sys.argv[1]) if l.strip()); sys.exit(0 if float(d['clickhouse_backup_last_success_timestamp_seconds'])>1.7e9 and d['clickhouse_backup_failed_total']=='0' else 1)" "$W/bkmetric.txt"
chk "a backup name that already exists is refused (no overwrite)" bash -c "! bash '$U/bootstrap/dc.sh' --profile backup run --rm -T backup drill1 </dev/null >/dev/null 2>&1"
# a refused BACKUP still shows up in system.backups as BACKUP_FAILED: these run AFTER the freshness metric was checked
denied "backup cannot read application data (BACKUP privilege only)" backup "SELECT count() FROM app.events"
denied "backup cannot create users" backup "CREATE USER zz_x IDENTIFIED WITH sha256_hash BY 'aa'"
denied "backup cannot BACKUP to a disk that is not its own (default)" backup "BACKUP DATABASE app TO Disk('default', 'zz.zip')"
denied "backup cannot BACKUP the system database" backup "BACKUP DATABASE system TO Disk('backups', 'zz2.zip')"
denied "backup cannot BACKUP the ledger" backup "BACKUP TABLE app_meta.schema_migrations TO Disk('backups', 'zz3.zip')"
denied "backup cannot RESTORE (or read an archive back)" backup "RESTORE DATABASE app AS zz FROM Disk('backups', 'drill1.zip')"
ADM -q "DROP DATABASE app_restore" >/dev/null 2>&1

# ---------- migrations: lock, concurrency, a failure halfway ----------
mkdir -p "$W/mig"; cp "$U"/migrations/0*.sql "$W/mig/"
printf -- '-- ok\nALTER TABLE app.events ADD COLUMN IF NOT EXISTS live_a String;\n' >"$W/mig/0005_t5.sql"
# the pinned ClickHouse image has no python3: the ONE classifier (migration_policy.py) runs in the compose `policy` service over the files the job will mount and writes
# the verdict the runner checks; a refusal is printed as the policy prints it and the runner is never started (--no-deps: the real migrations/ directory is not re-classified
# over the scratch verdict)
POLRUN() { DC run --rm -T --no-deps -v "$W/mig:/migrations-x:ro" --entrypoint python3 policy -I -B /bootstrap/migration_policy.py --verdict /migrations-x /var/tmp/verdict </dev/null; }
RUNNER() { DC run --rm -T --no-deps -v "$W/mig:/migrations-x:ro" -e MIGRATIONS_DIR=/migrations-x "$@" bootstrap </dev/null; }
MIGRUN() { if ! POLRUN >"$W/pol.out" 2>&1; then cat "$W/pol.out"; return 1; fi; RUNNER "$@"; }
ADM -q "CREATE TABLE app_meta.migration_lock (x UInt8) ENGINE = Memory COMMENT 'held by the live test'" >/dev/null 2>&1
MIGRUN -e MIGRATE_LOCK_WAIT=2 >"$W/lock.out" 2>&1; lrc=$?
if [ $lrc -eq 75 ] && grep -q 'lock: another migration is running' "$W/lock.out" && grep -q 'held by the live test' "$W/lock.out"; then ok "a held lock makes the migrator exit 75 and name the holder"; else bad "lock refusal (rc=$lrc)"; tail -2 "$W/lock.out"; fi
ADM -q "DROP TABLE app_meta.migration_lock" >/dev/null 2>&1
# ONE policy run (the one-shot job that precedes the migrators; it deletes the old verdict before writing, so two of them at once would race over the shared verdict volume), then the
# two RUNNERS at once over the same verdict
POLRUN >"$W/pol-c.out" 2>&1 || { bad "the verdict for the concurrent run: the policy service refused the live migrations"; cat "$W/pol-c.out"; }
( RUNNER -e MIGRATE_LOCK_WAIT=60 >"$W/ma.out" 2>&1; echo $? >"$W/ma.rc" ) & pa=$!
( RUNNER -e MIGRATE_LOCK_WAIT=60 >"$W/mb.out" 2>&1; echo $? >"$W/mb.rc" ) & pb=$!
wait $pa $pb
ADM -q "SELECT count() FROM app_meta.schema_migrations WHERE version = 5 AND state = 'applied' FORMAT TSV" >"$W/m5.tsv"
if [ "$(cat "$W/ma.rc")" = 0 ] && [ "$(cat "$W/mb.rc")" = 0 ] && [ "$(tr -d '[:space:]' <"$W/m5.tsv")" = 1 ]; then ok "two migrators at once: both exit 0, migration 5 applied exactly once"; else bad "concurrent migrators (rc $(cat "$W/ma.rc") $(cat "$W/mb.rc"), applied $(cat "$W/m5.tsv"))"; fi
ADM -q "SELECT count() FROM system.tables WHERE database = 'app_meta' AND name = 'migration_lock' FORMAT TSV" >"$W/l0.tsv"
if [ "$(tr -d '[:space:]' <"$W/l0.tsv")" = 0 ]; then ok "the lock table is gone after both runs"; else bad "lock table left behind"; fi
printf -- '-- passes the policy, the SERVER refuses it (AFTER names a column that does not exist)\nALTER TABLE app.events ADD COLUMN IF NOT EXISTS live_b String AFTER no_such_column;\n' >"$W/mig/0006_bad.sql"
MIGRUN >"$W/fail.out" 2>&1; frc=$?
if [ $frc -ne 0 ] && grep -q 'failed: 0006_bad.sql' "$W/fail.out"; then ok "a migration failing halfway stops the runner"; else bad "failing migration was not refused"; tail -2 "$W/fail.out"; fi
MIGRUN >"$W/dirty.out" 2>&1; drc=$?
if [ $drc -ne 0 ] && grep -q 'DIRTY: 0006_bad' "$W/dirty.out"; then ok "the ledger is DIRTY: the next run refuses and says what to do"; else bad "dirty state not enforced"; tail -2 "$W/dirty.out"; fi
ADM -q "ALTER TABLE app_meta.schema_migrations DELETE WHERE version = 6 SETTINGS mutations_sync = 2" >/dev/null 2>&1
printf -- 'ALTER TABLE app.events ADD COLUMN IF NOT EXISTS live_b String;\n' >"$W/mig/0006_bad.sql"
if MIGRUN >"$W/fixed.out" 2>&1 && grep -q 'applied 0006_bad.sql' "$W/fixed.out"; then ok "after the operator resolves it, the fixed file applies"; else bad "recovery after dirty"; fi
printf -- 'ALTER TABLE app.events ADD COLUMN IF NOT EXISTS live_b Nullable(String);\n' >"$W/mig/0006_bad.sql"
if MIGRUN >"$W/chg.out" 2>&1; then bad "an edited applied migration was accepted"; elif grep -q 'checksum: 0006_bad.sql changed' "$W/chg.out"; then ok "an applied migration that was edited is refused (checksum)"; else bad "checksum refusal text"; fi
ADM -q "SELECT count() FROM app.events FORMAT TSV" >"$W/ev0.tsv"
printf -- 'ALTER TABLE app.events MODIFY TTL event_time + INTERVAL 1 DAY;\n' >"$W/mig/0007_ttl.sql"
MIGRUN >"$W/ttl.out" 2>&1; trc=$?
ADM -q "SELECT count() FROM app.events FORMAT TSV" >"$W/ev1.tsv"
if [ $trc -ne 0 ] && grep -q 'ALTER action MODIFY TTL is not on the allowlist' "$W/ttl.out" && cmp -s "$W/ev0.tsv" "$W/ev1.tsv" && [ "$(tr -d '[:space:]' <"$W/ev1.tsv")" = 600000 ]; then ok "MODIFY TTL in a normal migration is refused BEFORE it runs: app.events still holds 600000 rows"; else bad "MODIFY TTL migration was not refused cleanly"; tail -2 "$W/ttl.out"; fi
rm -f "$W/mig/0007_ttl.sql"
printf -- 'ALTER TABLE app.events ADD COLUMN IF NOT EXISTS live_b String;\n' >"$W/mig/0006_bad.sql"
# the destructive lane on a table HOLDING DATA (app.events: the seed above): a refusal must leave every row and the ledger untouched
ADM -q "SELECT count() FROM app.events FORMAT TSV" >"$W/n0.tsv"; N0=$(tr -d '[:space:]' <"$W/n0.tsv")
printf -- '-- guard: app.events\nALTER TABLE app.events MODIFY TTL event_time + INTERVAL 3 YEAR;\n' >"$W/mig/0007_ttl_destructive.sql"
cnt() { ADM -q "SELECT count() FROM app.events FORMAT TSV" | tr -d '[:space:]'; }
MIGRUN >"$W/d1.out" 2>&1; d1=$?; c1=$(cnt)
if [ "$N0" -gt 0 ] && [ $d1 -ne 0 ] && grep -q 'destructive: 0007_ttl_destructive.sql is refused by default' "$W/d1.out" && [ "$c1" = "$N0" ]; then ok "a destructive migration is refused by default on a table holding $N0 rows (count still $c1)"; else bad "destructive default refusal (rows $N0 -> $c1)"; tail -2 "$W/d1.out"; fi
MIGRUN -e MIGRATE_ALLOW_DESTRUCTIVE=7 -e MIGRATE_EXPECT_ROWS=5 >"$W/d2.out" 2>&1; d2=$?; c2=$(cnt)
ADM -q "SELECT count() FROM app_meta.schema_migrations WHERE version = 7 FORMAT TSV" >"$W/v7.tsv"
if [ $d2 -ne 0 ] && grep -q "guard: 0007_ttl_destructive.sql expects app.events to hold 5 rows, it holds $N0" "$W/d2.out" && [ "$c2" = "$N0" ] && [ "$(tr -d '[:space:]' <"$W/v7.tsv")" = 0 ]; then ok "a wrong MIGRATE_EXPECT_ROWS is refused: count still $c2, no ledger row (not dirty)"; else bad "row-count guard (rows $N0 -> $c2)"; tail -2 "$W/d2.out"; fi
MIGRUN -e MIGRATE_ALLOW_DESTRUCTIVE=7 -e MIGRATE_EXPECT_ROWS="$N0" >"$W/d3.out" 2>&1; c3=$(cnt)
ADM -q "SELECT position(create_table_query, 'toIntervalYear(3)') > 0 OR position(create_table_query, '3 YEAR') > 0 FROM system.tables WHERE database = 'app' AND name = 'events' FORMAT TSV" >"$W/t5.tsv"
ADM -q "SELECT count() FROM app_meta.schema_migrations WHERE version = 7 AND state = 'applied' FORMAT TSV" >"$W/v7a.tsv"
if grep -q 'applied 0007_ttl_destructive.sql' "$W/d3.out" && [ "$(tr -d '[:space:]' <"$W/t5.tsv")" = 1 ] && [ "$c3" = "$N0" ] && [ "$(tr -d '[:space:]' <"$W/v7a.tsv")" = 1 ]; then ok "the right MIGRATE_EXPECT_ROWS runs it as ch_admin: TTL changed, $c3 rows kept, ledger version 7 applied"; else bad "destructive run (rows $N0 -> $c3)"; tail -2 "$W/d3.out"; fi
MIGRUN >"$W/d4.out" 2>&1; d4=$?
if [ $d4 -eq 0 ] && grep -q 'migrate: 0 applied' "$W/d4.out" && [ "$(cnt)" = "$N0" ]; then ok "a re-run is a no-op (0 applied, rows unchanged)"; else bad "re-run after the destructive migration"; tail -2 "$W/d4.out"; fi
rm -f "$W/mig/0007_ttl_destructive.sql"
printf -- 'DROP TABLE app.events;\n' >"$W/mig/0007_drop.sql"
if MIGRUN >"$W/drop.out" 2>&1; then bad "a DROP migration was accepted"; elif grep -q "statements: 0007_drop.sql" "$W/drop.out"; then ok "a DROP migration is refused by the runner"; else bad "drop refusal text"; fi
rm -f "$W/mig/0007_drop.sql"; printf -- '-- guard: app.events\nALTER TABLE app.events MODIFY TTL event_time + INTERVAL 3 YEAR;\n' >"$W/mig/0007_ttl_destructive.sql"
# a second MV into the rollup would count every row twice; a guard naming another table would let a count on A bless a change to B: both are refused by the classifier before anything runs
ADM -q "SELECT sum(events) FROM app.events_hourly FORMAT TSV" >"$W/h0.tsv"
POLRUN >"$W/pol-ok.out" 2>&1 || { bad "the baseline verdict: the policy service refused the live migrations"; cat "$W/pol-ok.out"; }
printf -- 'CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv2 TO app.events_hourly AS\nSELECT tenant_id, event_type, toStartOfHour(event_time) AS hour, count() AS events, sum(amount) AS amount\nFROM app.events\nGROUP BY tenant_id, event_type, hour;\n' >"$W/mig/0008_mv2.sql"
MIGRUN >"$W/mv2.out" 2>&1; mrc=$?
ADM -q "SELECT count() FROM system.tables WHERE database = 'app' AND name = 'events_hourly_mv2' FORMAT TSV" >"$W/mv2.tsv"
if [ $mrc -ne 0 ] && grep -q 'more than one materialized view writes into app.events_hourly' "$W/mv2.out" && [ "$(tr -d '[:space:]' <"$W/mv2.tsv")" = 0 ]; then ok "a second materialized view into the rollup is refused (no view created)"; else bad "second MV was not refused"; tail -2 "$W/mv2.out"; fi
# the stale-verdict attack: the verdict of the classified set, replayed over a set that now holds the double-counting view (the policy service is NOT re-run). The runner
# compares the verdict with the files it sees and refuses; nothing is created and the rollup does not move.
# the refusal above made the policy service delete its verdict (it deletes any old one first), so: classify the clean set again (a fresh verdict), THEN add the file, then run ONLY the runner
rm -f "$W/mig/0008_mv2.sql"
POLRUN >"$W/pol-re.out" 2>&1 || { bad "the baseline verdict (second): the policy service refused the live migrations"; cat "$W/pol-re.out"; }
printf -- 'CREATE MATERIALIZED VIEW IF NOT EXISTS app.events_hourly_mv2 TO app.events_hourly AS\nSELECT tenant_id, event_type, toStartOfHour(event_time) AS hour, count() AS events, sum(amount) AS amount\nFROM app.events\nGROUP BY tenant_id, event_type, hour;\n' >"$W/mig/0008_mv2.sql"
ADM -q "SELECT sum(events) FROM app.events_hourly FORMAT TSV" >"$W/h1.tsv"
RUNNER >"$W/stale.out" 2>&1; src=$?
ADM -q "SELECT count() FROM system.tables WHERE database = 'app' AND name = 'events_hourly_mv2' FORMAT TSV" >"$W/mv2b.tsv"
ADM -q "SELECT sum(events) FROM app.events_hourly FORMAT TSV" >"$W/h2.tsv"
if [ $src -ne 0 ] && grep -q 'the verdict does not list exactly the migration files present' "$W/stale.out" && [ "$(tr -d '[:space:]' <"$W/mv2b.tsv")" = 0 ] && cmp -s "$W/h1.tsv" "$W/h2.tsv" && cmp -s "$W/h0.tsv" "$W/h2.tsv"; then ok "a verdict for another file set is refused by the runner: no view created, rollup sum unchanged"; else bad "stale verdict accepted"; tail -2 "$W/stale.out"; fi
rm -f "$W/mig/0008_mv2.sql"; printf -- '-- guard: app.events_hourly\nALTER TABLE app.events MODIFY TTL event_time + INTERVAL 9 YEAR;\n' >"$W/mig/0008_x_destructive.sql"
MIGRUN -e MIGRATE_ALLOW_DESTRUCTIVE=8 -e MIGRATE_EXPECT_ROWS=0 >"$W/gt.out" 2>&1; grc=$?
if [ $grc -ne 0 ] && grep -q "needs a '-- guard: app.events' line naming its table" "$W/gt.out" && [ "$(cnt)" = "$N0" ]; then ok "a guard on another table than the altered one is refused (rows $N0 kept)"; else bad "guard/table mismatch accepted"; tail -2 "$W/gt.out"; fi
rm -f "$W/mig/0008_x_destructive.sql"
# LIVE-ONLY, NOT RUN in the hermetic suite: the SECOND parser. A deliberately weakened policy copy (its statement count forced to 1, its one-statement refusal off) accepts a
# two-statement file and writes a verdict that claims statements=1 over it; the runner, started with that same weakened copy so the verdict names the policy it sees, hands the
# private copy to the SERVER's own parser (clickhouse-format in the bootstrap image) and must refuse before any database session: neither column may exist afterwards.
cp "$U/bootstrap/migration_policy.py" "$W/weak.py"
sed -i.bak -e 's/if len(stt) != 1: fail(/if len(stt) < 1: fail(/' -e 's/nstmts\[f\] = len(stt)/nstmts[f] = 1/' "$W/weak.py"; rm -f "$W/weak.py.bak"; chmod 0644 "$W/weak.py"
printf -- 'ALTER TABLE app.events ADD COLUMN IF NOT EXISTS live_two String;\nALTER TABLE app.events ADD COLUMN IF NOT EXISTS live_three String;\n' >"$W/mig/0008_two.sql"
if ! cmp -s "$U/bootstrap/migration_policy.py" "$W/weak.py" && DC run --rm -T --no-deps -v "$W/mig:/migrations-x:ro" -v "$W/weak.py:/bootstrap/migration_policy.py:ro" --entrypoint python3 policy -I -B /bootstrap/migration_policy.py --verdict /migrations-x /var/tmp/verdict >"$W/weakpol.out" 2>&1 </dev/null; then
  RUNNER -v "$W/weak.py:/bootstrap/migration_policy.py:ro" >"$W/two.out" 2>&1; twrc=$?
  ADM -q "SELECT count() FROM system.columns WHERE database = 'app' AND table = 'events' AND name IN ('live_two', 'live_three') FORMAT TSV" >"$W/two.tsv"
  if [ $twrc -ne 0 ] && grep -q "REFUSE: server-parser: 0008_two.sql: the policy counted statements=1, the server's own parser" "$W/two.out" && [ "$(tr -d '[:space:]' <"$W/two.tsv")" = 0 ]; then ok "a two-statement file the (weakened) policy accepted is refused by the server's own parser before any session: no column created"; else bad "second parser did not refuse the two-statement file"; tail -3 "$W/two.out"; fi
else bad "the weakened policy copy was not built or did not accept the two-statement file"; tail -3 "$W/weakpol.out"; fi
rm -f "$W/mig/0008_two.sql"
# LIVE-ONLY, NOT RUN in the hermetic suite: the pinned client has no single-statement mode (--multiquery is "Obsolete, does nothing" at v26.8.45.6-lts), so two statements on one -q BOTH run.
# This probe records that fact against the real server: if a later client ever refuses or limits it, the README's "ONE STATEMENT PER FILE" paragraph must be revisited. The policy's
# verdict (statements=1 per file) is the only gate; a file that a deliberately weakened policy copy lets through as one statement WOULD execute as two here.
if [ "$(ADM -q "SELECT 1; SELECT 2 FORMAT TSV" 2>&1 | tr -d '[:space:]')" = 12 ]; then ok "the pinned client runs every statement it is given (the verdict's statements=1 is the single-statement guard)"; else bad "client multi-statement behaviour changed: re-read the README's one-statement paragraph"; fi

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
mapfile -t ids < <(docker ps -aq --filter "name=$PROJ"); docker inspect "${ids[@]}" >"$W/inspect.json" 2>/dev/null
sleep 1
if python3 -I - "$CLICKHOUSE_SECRETS_DIR" "$W" <<'PY'
import os, sys
sec, w = sys.argv[1], sys.argv[2]
vals = [open(os.path.join(sec, f), "rb").read() for f in os.listdir(sec) if f.endswith("_password")]
hits = []
for dp, dn, fn in os.walk(w):
    dn[:] = [d for d in dn if d not in ("sec", "bk")]
    for f in fn:
        if f == "curl.cfg": continue
        b = open(os.path.join(dp, f), "rb").read()
        for v in vals:
            if v and v in b: hits.append(f)
sys.exit(1 if hits else 0)
PY
then ok "no secret value appears in docker inspect of this stack or in any log of this run"; else bad "a secret value leaked into a log or docker inspect"; fi
[ $FAIL -eq 0 ] || dump_state | tail -12
[ $FAIL -eq 0 ]
