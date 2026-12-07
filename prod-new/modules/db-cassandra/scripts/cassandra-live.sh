#!/usr/bin/env bash
# cassandra-live.sh - needs Docker; NOT run in CI. One single-node stack under a UNIQUE compose project (LIVE_PROJECT, default
# cassl$$), TLS + authentication on, memory-limited (stack <= 2 GB). It proves, against the real engine:
#   settings    every row of conf/settings.table read back from system_views.settings
#   grants      system_auth holds EXACTLY conf/grants.table for every role (set equality both ways), no `cassandra` role
#   probes      TLS only, default login refused, JMX authenticated + read-only user, every row of conf/denials.table refused
#   migrate     two migrators queued behind the lock, a migration failing halfway, a refused DROP, a rerun refusing the dirty state
#   destructive the lane on a table HOLDING data: wrong count refused, wrong table refused, right count applied
#   queries     TRACING shows a single-partition read and the declared consistency for every hot query
#   backup      snapshot -> restore into a fresh keyspace -> row counts + checksum over sorted rows
#   metrics     every name of observability/required-metrics.txt is in a scrape
# On any failure it prints docker inspect State (OOMKilled) and the last log lines BEFORE teardown. Prints PASS or FAIL + peak MiB.
set -uo pipefail
MOD=$(cd "$(dirname "$0")/.." && pwd); U=$MOD/cassandra
PROJ=${LIVE_PROJECT:-cassl$$}
T=$(mktemp -d "${TMPDIR:-/tmp}/cassandra-live.XXXXXX"); SEC=$T/secrets
export CASSANDRA_SECRETS_DIR=$SEC CASSANDRA_BACKUP_DIR=$T/backups CASSANDRA_PROJECT=$PROJ CASSANDRA_PORT=$((20000 + RANDOM % 9000))
DC=(bash "$U/bootstrap/dc.sh" --obs)
fails=0; peak=0; t0=$(date +%s)
say() { printf '%s\n' "$*"; }
ok() { say "ok   $1"; }
no() { say "FAIL $1"; fails=$((fails+1)); }
check() { local name=$1; shift; if "$@"; then ok "$name"; else no "$name"; return 1; fi; }
# shellcheck disable=SC2086  # $ids is a list of container ids
mem() { local m ids; ids=$(docker ps -q --filter "label=com.docker.compose.project=$PROJ"); m=$(docker stats --no-stream --format '{{.MemUsage}}' $ids 2>/dev/null | awk '{v=$1; if (v ~ /GiB/) {sub(/GiB/,"",v); v*=1024} else if (v ~ /MiB/) {sub(/MiB/,"",v)} else {v=0}; s+=v} END{printf "%d", s}'); [ "${m:-0}" -le "$peak" ] || peak=$m; }
TN=${PROJ}-tools-live
TL() { docker exec -i "$TN" "$@"; }
TB() { docker exec -i "$TN" bash -eu "$@"; }
# shellcheck disable=SC2016  # the container shell expands $1
adm() { TB -c '. /bootstrap/lib.sh; cq_prep admin; cq admin -e "$1"' _ "$1"; }
# shellcheck disable=SC2016

admv() { TB -c '. /bootstrap/lib.sh; cq_prep admin; cq_val admin "$1"' _ "$1"; }
finish() {
  local rc=0
  if [ "$fails" -ne 0 ]; then
    rc=1
    say "--- container state (before teardown) ---"
    for c in $(docker ps -aq --filter "label=com.docker.compose.project=$PROJ"); do docker inspect -f '{{.Name}} State: {{json .State}}' "$c" | cut -c1-400; done
    say "--- last log lines ---"; docker logs --tail 40 "${PROJ}-cassandra-1" 2>&1 | grep -v CompileCommand | cut -c1-240 | tail -40
  fi
  docker rm -f "$TN" >/dev/null 2>&1
  "${DC[@]}" down -v --remove-orphans >/dev/null 2>&1
  left=$(docker ps -aq --filter "label=com.docker.compose.project=$PROJ" | wc -l | tr -d ' ')
  rm -rf "$T"
  say "peak memory ${peak} MiB (cassandra + exporter + tools, sampled); leftover containers: $left; wall $(( $(date +%s) - t0 ))s"
  [ "$left" = 0 ] || rc=1
  if [ "$rc" = 0 ]; then say "PASS"; else say "FAIL ($fails failed steps)"; fi
  exit "$rc"
}
trap 'finish' EXIT
trap 'fails=$((fails+1)); say "FAIL interrupted"; exit 1' INT TERM

mkdir -p "$T/backups"; chmod 0777 "$T/backups"
bash "$U/bootstrap/tls-init.sh" "$SEC" >/dev/null || { no "tls-init"; exit 1; }
# a hostile password for one role: & ' \ $ " and a space must survive file -> credentials file -> CQL literal
chmod 0600 "$SEC/cassandra_app_ro_password"; printf '%s\n' "p a&s's\\w\$rd\"x" > "$SEC/cassandra_app_ro_password"; chmod 0400 "$SEC/cassandra_app_ro_password"
"${DC[@]}" up -d --wait cassandra exporter >"$T/up.log" 2>&1 || { no "stack up"; tail -5 "$T/up.log"; exit 1; }
mem; ok "stack up (database + exporter healthy)"
mkdir -p "$T/mig"
"${DC[@]}" run -d --name "$TN" -v "$T/mig:/mig:ro" tools -c 'sleep 7200' >/dev/null 2>&1 || { no "tools container"; exit 1; }
TL /bootstrap/init.sh >"$T/init.log" 2>&1 || { no "init"; tail -5 "$T/init.log"; exit 1; }
ok "init"; mem

# ---- settings: the same table the hermetic check reads
TL /bootstrap/readback.sh settings > "$T/settings.out" 2>"$T/settings.err"
python3 -I - "$U/conf/settings.table" "$T/settings.out" <<'PY' > "$T/settings.res"
import sys
exp, got = [], {}
for l in open(sys.argv[1]):
    l = l.strip()
    if l and not l.startswith("#"):
        k, v, w = [x.strip() for x in l.split("|")]
        if w == "both": exp.append((k, v))
for l in open(sys.argv[2]):
    if "|" in l:
        k, v = l.rstrip("\n").split("|", 1); got[k.strip()] = v.strip()
norm = lambda v: v.split(".")[-1] if v.startswith("org.apache") else v.lower()
bad = [(k, v, got.get(k)) for k, v in exp if k not in got or norm(got[k]) != norm(v)]
for k, v, g in bad: print("setting %s: want %r, live %r" % (k, v, g))
print("rows %d" % len(exp)); sys.exit(1 if bad or not exp else 0)
PY
rcs=$?; check "settings read-back ($(tail -1 "$T/settings.res"))" test "$rcs" = 0 || cat "$T/settings.res"

# ---- migrations: queued behind the lock, then a failure halfway
adm "INSERT INTO app_ledger.migration_lock (name, owner) VALUES ('migrate', 'holdtest') USING TTL 120;" >/dev/null 2>&1
TL /bootstrap/migrate.sh > "$T/a.log" 2>&1 & pa=$!
TL /bootstrap/migrate.sh > "$T/b.log" 2>&1 & pb=$!
for _ in $(seq 1 90); do [ "$(grep -l 'waiting for the migration lock' "$T/a.log" "$T/b.log" 2>/dev/null | wc -l | tr -d ' ')" = 2 ] && break; sleep 1; done
both=$(grep -l 'waiting for the migration lock' "$T/a.log" "$T/b.log" 2>/dev/null | wc -l | tr -d ' ')
adm "DELETE FROM app_ledger.migration_lock WHERE name='migrate';" >/dev/null 2>&1
wait "$pa"; ra=$?; wait "$pb"; rb=$?; mem
ap=$(cat "$T/a.log" "$T/b.log" | grep -c '^applied '); sk=$(cat "$T/a.log" "$T/b.log" | grep -c '^skip ')
check "two migrators queued behind one lock (both waited=$both, rc $ra/$rb, applied=$ap skipped=$sk)" test "$both" = 2 -a "$ra" = 0 -a "$rb" = 0 -a "$ap" = 5 -a "$sk" = 5
check "ledger: 5 versions, all applied, lock released" test "$(adm "SELECT version FROM app_ledger.schema_migrations;" | grep -cE '^ *000[1-5]')" = 5 -a -z "$(admv "SELECT owner FROM app_ledger.migration_lock WHERE name='migrate'")"
mkdir -p "$T/mig/m6" "$T/mig/m7"; cp "$U"/migrations/*.cql "$T/mig/m6/"; cp "$U"/migrations/*.cql "$T/mig/m7/"
printf 'CREATE TABLE IF NOT EXISTS app.half_a (id int PRIMARY KEY);\nCREATE INDEX IF NOT EXISTS half_idx ON app.half_a (id);\n' > "$T/mig/m6/0006_halfway.cql"
docker exec -i -e MIGDIR=/mig/m6 "$TN" /bootstrap/migrate.sh > "$T/h.log" 2>&1; rh=$?
check "a migration failing halfway: rc!=0 ($rh), earlier statement kept, ledger 'started', lock released" test "$rh" != 0 -a "$(admv "SELECT state FROM app_ledger.schema_migrations WHERE version='0006'")" = started -a "$(admv "SELECT table_name FROM system_schema.tables WHERE keyspace_name='app' AND table_name='half_a'")" = half_a -a -z "$(admv "SELECT owner FROM app_ledger.migration_lock WHERE name='migrate'")"
docker exec -i -e MIGDIR=/mig/m6 "$TN" /bootstrap/migrate.sh > "$T/h2.log" 2>&1; rh2=$?
c=0; [ "$rh2" != 0 ] && grep -q "is started" "$T/h2.log" && c=1
check "the dirty state is refused on the next run (rc $rh2)" test "$c" = 1
printf 'DROP TABLE app.half_a;\n' > "$T/mig/m7/0006_drop.cql"
docker exec -i -e MIGDIR=/mig/m7 "$TN" /bootstrap/migrate.sh > "$T/d.log" 2>&1; rd=$?
c=0; [ "$rd" != 0 ] && grep -q REFUSED "$T/d.log" && [ "$(admv "SELECT state FROM app_ledger.schema_migrations WHERE version='0006'")" = started ] && c=1
check "DROP in a migration is refused before anything runs (rc $rd); the ledger still shows only the halfway row" test "$c" = 1
TL /bootstrap/seed.sh > "$T/seed.log" 2>&1; check "seed data (app_rw)" grep -q seeded "$T/seed.log"

# ---- grants: set equality, both directions, every role
TL /bootstrap/readback.sh grants > "$T/grants.out" 2>&1; TL /bootstrap/readback.sh roles > "$T/roles.out" 2>&1
mtabs=$(python3 -I "$U/bootstrap/cqlclass.py" model "$U/migrations" | python3 -I -c 'import json,sys; print(" ".join(json.load(sys.stdin)))')   # the migrator's per-table ALTER rows are derived from the migrations, not listed
python3 -I - "$U/conf/grants.table" "$T/grants.out" "$T/roles.out" "$mtabs" <<'PY' > "$T/grants.res"
import sys
roles, want = {}, set()
for l in open(sys.argv[1]):
    l = l.strip()
    if l and not l.startswith("#"):
        r, lg, su, p, res = [x.strip() for x in l.split("|")]
        roles[r] = (lg.lower(), su.lower())
        if p != "-": want.add((r, p, res))
def res_of(x):
    if x.startswith("data/"):
        parts = x[5:].split("/")
        return "<keyspace %s>" % parts[0] if len(parts) == 1 else "<table %s.%s>" % (parts[0], parts[1])
    return x
have = set()
for l in open(sys.argv[2]):
    if l.count("|") == 2 and not l.startswith("role|"):
        r, res, ps = l.strip().split("|")
        for p in ps.split(","):
            if p: have.add((r, p, res_of(res)))
live = {}
for l in open(sys.argv[3]):
    if l.count("|") == 2 and not l.startswith("role|"):
        r, lg, su = l.strip().split("|"); live[r] = (lg.lower(), su.lower())
for t_ in sys.argv[4].split(): want.add(("app_migrator", "ALTER", "<table app.%s>" % t_))
want.add(("app_migrator", "ALTER", "<table app.half_a>"))   # the fixture table of the halfway-failure test, created through the runner like any table
for x in sorted(want - have): print("missing grant", x)
for x in sorted(have - want): print("EXTRA grant", x)
if live != roles: print("roles differ: live %s pinned %s" % (sorted(live.items()), sorted(roles.items())))
print("%d grants, %d roles" % (len(want), len(roles)))
sys.exit(1 if (want ^ have) or live != roles or not want else 0)
PY
rcg=$?; check "grants equal conf/grants.table ($(tail -1 "$T/grants.res"))" test "$rcg" = 0 || cat "$T/grants.res"

# ---- probes (TLS, default login, JMX, denials)
TL /bootstrap/probe.sh > "$T/probe.out" 2>&1
check "probes: $(grep -c '^PROBE ok' "$T/probe.out") ok, $(grep -c '^PROBE FAIL' "$T/probe.out") failed" test "$(grep -c '^PROBE FAIL' "$T/probe.out")" = 0 -a "$(grep -c '^PROBE ok' "$T/probe.out")" -ge 20
grep '^PROBE FAIL' "$T/probe.out" | cut -c1-300

# ---- replication: pinned value (the CREATE KEYSPACE statements of 10-roles.cql) vs what the node holds, before and after the migrator
# goes AROUND the runner with cqlsh. The migrator has no keyspace-level ALTER (the server refuses it); the read-back is the detective control.
pinned=$(grep -E "^CREATE KEYSPACE IF NOT EXISTS (app|app_ledger) " "$U/bootstrap/10-roles.cql" | sed -E "s/^CREATE KEYSPACE IF NOT EXISTS ([a-z_]+) .*'datacenter1': ([0-9]+).*/\\1 \\2/" | sort)
TL /bootstrap/readback.sh replication 2>&1 | sort > "$T/repl.before"
check "replication read-back equals the pinned value ($(tr '\n' ',' < "$T/repl.before"))" test -n "$pinned" -a "$(cat "$T/repl.before")" = "$pinned"
TL /bootstrap/alter-probe.sh > "$T/alter.out" 2>&1
TL /bootstrap/readback.sh replication 2>&1 | sort > "$T/repl.after"
# the migrator holds ALTER per TABLE only (granted by the runner after each CREATE TABLE), never on the keyspace: the server must refuse
check "migrator going around the runner: ALTER KEYSPACE refused by the server ($(head -c 110 "$T/alter.out" | tr '\n' ' '))" grep -qE '^REFUSED: .*(Unauthorized|has no ALTER permission)' "$T/alter.out"
check "replication unchanged after the attempt (read-back == pinned $(tr '\n' ',' <<<"$pinned"))" test "$(cat "$T/repl.after")" = "$pinned"

# ---- destructive lane on a table HOLDING data
n=$(admv "SELECT count(*) FROM app.customers_by_id")
TL /bootstrap/migrate.sh --destructive - --table app.customers_by_id --expect-count 99 <<<"TRUNCATE app.customers_by_id;" > "$T/x1.log" 2>&1; r1=$?
check "destructive: wrong count refused (rc $r1), $n row(s) still there" test "$r1" != 0 -a "$(admv "SELECT count(*) FROM app.customers_by_id")" = "$n" -a "$n" -ge 1
TL /bootstrap/migrate.sh --destructive - --table app.customers_by_id --expect-count "$n" <<<"TRUNCATE app.orders_by_customer_month;" > "$T/x2.log" 2>&1; r2=$?
c=0; [ "$r2" != 0 ] && grep -q 'operator named' "$T/x2.log" && [ "$(admv "SELECT count(*) FROM app.orders_by_customer_month")" -ge 1 ] && c=1
check "destructive: a statement on another table than --table refused (rc $r2), orders intact" test "$c" = 1
TL /bootstrap/migrate.sh --destructive - --table app.customers_by_id --expect-count "$n" <<<"TRUNCATE app.customers_by_id;" > "$T/x3.log" 2>&1; r3=$?
check "destructive: right table + right count applied (rc $r3), table now empty" test "$r3" = 0 -a "$(admv "SELECT count(*) FROM app.customers_by_id")" = 0
TL /bootstrap/seed.sh > "$T/seed2.log" 2>&1

# ---- hot queries: tracing
TL /bootstrap/trace-queries.sh > "$T/trace.out" 2>&1
check "trace: $(grep -c '^TRACE ok' "$T/trace.out") queries on a single partition" test "$(grep -c '^TRACE ok' "$T/trace.out")" = "$(find "$U/queries" -name '*.cql' | wc -l | tr -d ' ')" -a "$(grep -c '^TRACE FAIL' "$T/trace.out")" = 0
grep '^TRACE FAIL' "$T/trace.out" | cut -c1-300

# ---- backup -> restore elsewhere -> counts + checksum
TL /bootstrap/backup.sh backup live1 > "$T/bk.log" 2>&1; rb1=$?
TL /bootstrap/backup.sh restore live1 app_restore > "$T/rs.log" 2>&1; rs=$?
nrest=$(grep -c '^restore OK' "$T/rs.log"); rows=$(awk '$1=="readings_by_device_day"{print $2}' "$T/bk.log")
check "backup drill: backup rc $rb1, restore rc $rs, $nrest tables restored with equal rows+checksum (readings rows=$rows)" test "$rb1" = 0 -a "$rs" = 0 -a "$nrest" -ge 3 -a "$nrest" = "$(TB -c 'grep -c . /backups/live1/manifest.txt')" -a "${rows:-0}" -ge 50
check "backup freshness file written" test "$(TB -c 'cat /backups/backup_last_success.prom')" != ""

# ---- metrics
TB -c 'python3 -I - <<PY
import re, sys, time, urllib.request
names = [l.split()[0] for l in open("/obs/required-metrics.txt") if l.strip() and not l.startswith("#")]
body = ""
for _ in range(25):
    try:
        body = urllib.request.urlopen("http://127.0.0.1:9404/metrics", timeout=15).read().decode()
        if "jmx_scrape_error 0" in body or "cassandra_jvm_uptime_ms" in body: break
    except Exception: pass
    time.sleep(1)
missing = [n for n in names if not re.search(r"^%s[{ ]" % re.escape(n), body, re.M)]
print("missing: %s" % missing if missing else "all %d present" % len(names)); sys.exit(1 if missing else 0)
PY' > "$T/metrics.out" 2>&1
check "metrics: $(tail -1 "$T/metrics.out" | cut -c1-200)" test "$(tail -1 "$T/metrics.out" | cut -c1-3)" = all
mem
oom=$(docker inspect -f '{{.State.OOMKilled}}' "${PROJ}-cassandra-1" 2>/dev/null)
check "database container not OOM killed (peak ${peak} MiB, limit 2048)" test "$oom" = false -a "$peak" -le 2048
