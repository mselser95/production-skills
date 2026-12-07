#!/usr/bin/env bash
# opensearch-live.sh - needs Docker; NOT run in CI. Brings the module's single-node stack up in its OWN compose project (unique name),
# shellcheck disable=SC2016  # the JSON bodies are single-quoted on purpose
# loads the security configuration, applies the migrations, then proves against the RUNNING node:
#   settings   every row of conf/settings.table read back from _nodes/settings (security rows by behaviour: the plugin hides them)
#   auth       anonymous 401, plain HTTP refused, TLS 1.1 refused, default admin:admin refused, client-certificate login works,
#              a password with & ' \ $ " and a space logs in
#   roles      each role's limits by attempting the forbidden action (ro cannot index, rw cannot create/delete an index, migrator cannot
#              drop the ledger or use a wildcard delete, monitor cannot read documents or write, snapshot cannot index)
#   gates      the query gate, the snapshot -> restore-into-a-renamed-index drill (count + sha256 over sorted ids), required metrics
#   migrations two migrators at once, a migration failing halfway (dirty, re-run refused), checksum drift, the destructive guard
# Then tears down ONLY its own project. OS_LIVE_ROOT=DIR runs against a copy of the module (used for hand mutants).
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
ROOT=${OS_LIVE_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}
U=$ROOT/opensearch
# shellcheck source=/dev/null
. "$U/bootstrap/lib.sh"
PASS=0; FAILN=0; SKIPN=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
ko() { FAILN=$((FAILN + 1)); printf 'FAIL %s\n' "$1"; }
skip() { SKIPN=$((SKIPN + 1)); printf 'SKIP %s\n' "$1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else ko "$1 (got '$2', want '$3')"; fi; }
for t in docker curl python3 openssl; do command -v "$t" >/dev/null || { echo "FAIL missing tool $t"; exit 1; }; done
TMP=$(mktemp -d "${TMPDIR:-/tmp}/os-live.XXXXXX"); chmod 0700 "$TMP"
PROJ="${OS_LIVE_PROJECT:-osl$$$(date +%s | tail -c 5)}"; export OS_PROJECT=$PROJ OS_SECRETS_DIR=$TMP/sec OS_SNAPSHOT_DIR=$TMP/snap OS_PORT="" OS_EXPORTER_PORT=""
mkdir -p "$TMP/sec" "$TMP/snap" "$TMP/w"; chmod 0777 "$TMP/snap"
D() { dc "$PROJ" --obs "$@"; }
cleanup() { kill "${SAMPLER:-0}" 2>/dev/null; D down -v --remove-orphans >/dev/null 2>&1; rm -rf "$TMP"; }
trap cleanup EXIT
dump() {
  echo "--- container state"; D ps -a 2>&1 | tail -8
  CID=$(D ps -aq opensearch 2>/dev/null | head -1)
  [ -n "$CID" ] && { printf 'docker inspect State: '; docker inspect -f '{{json .State}}' "$CID" 2>&1 | head -c 600; echo; docker stats --no-stream "$CID" 2>&1 | tail -2; }
  D logs --tail 40 opensearch 2>&1 | grep -v WARNING | tail -40
}
die() { echo "FAIL $1"; dump; exit 1; }

# a password with every troublesome character, for app_rw (tls-init keeps an existing file)
printf '%s' "p&ss'w\\o\$r\"d x" > "$TMP/sec/os_app_rw_password"; chmod 0400 "$TMP/sec/os_app_rw_password"
bash "$U/bootstrap/security-init.sh" "$TMP/sec" >/dev/null 2>"$TMP/init.err" || { cat "$TMP/init.err"; die "security-init"; }
S=$TMP/sec; CA=$S/os_ca
bash "$ROOT/scripts/opensearch-check.sh" >"$TMP/check.out" 2>&1 || { head -5 "$TMP/check.out"; die "the hermetic check is red: the module is not brought up"; }
# EVERY bring-up wait has a deadline: node, securityadmin and healthy together finish within OS_LIVE_BRINGUP_SECS (default 180) or this is a FAIL
tmo() { local s=$1 p w r; shift; "$@" & p=$!; ( sleep "$s"; pkill -TERM -P "$p" 2>/dev/null; kill "$p" 2>/dev/null ) >/dev/null 2>&1 & w=$!; wait "$p"; r=$?; kill "$w" 2>/dev/null; return $r; }
BEND=$(( $(date +%s) + ${OS_LIVE_BRINGUP_SECS:-180} ))
left() { local l=$(( BEND - $(date +%s) )); if [ "$l" -gt 5 ]; then echo "$l"; else echo 5; fi; }
tmo "$(left)" D up -d opensearch >"$TMP/up.log" 2>&1 || { cat "$TMP/up.log"; die "compose up (or the ${OS_LIVE_BRINGUP_SECS:-180}s bring-up deadline)"; }
tmo "$(left)" D run --rm -T securityadmin >"$TMP/sa.log" 2>&1 || { tail -5 "$TMP/sa.log"; die "securityadmin did not load the security configuration within the ${OS_LIVE_BRINGUP_SECS:-180}s bring-up deadline"; }
W90=$(left); [ "$W90" -gt 90 ] && W90=90
tmo "$(left)" D up -d --wait --wait-timeout "$W90" opensearch exporter >"$TMP/up2.log" 2>&1 || { tail -5 "$TMP/up2.log"; die "node never became healthy within the bring-up deadline"; }
PORT=$(D port opensearch 9200 | head -1 | sed 's/.*://'); EPORT=$(D port exporter 9114 | head -1 | sed 's/.*://')
URL=https://127.0.0.1:$PORT
ok "stack up (project $PROJ, TLS on $PORT)"
# req USER METHOD PATH [BODY]: prints the HTTP status, body in $TMP/out
req() { local c=000; for _ in 1 2 3 4; do c=$(req1 "$@"); [ "$c" != 000 ] && break; sleep 1.5; done; printf '%s' "$c"; }  # a refused connection (000) is retried; an HTTP answer never
req1() { local u=$1 m=$2 p=$3 b=${4:-}; if [ -n "$b" ]; then os_curl "$u" "$S/os_${u}_password" "$CA" "$URL$p" -X "$m" -H 'content-type: application/json' -d "$b" -o "$TMP/out" -w '%{http_code}'; else os_curl "$u" "$S/os_${u}_password" "$CA" "$URL$p" -X "$m" -o "$TMP/out" -w '%{http_code}'; fi; }
mig() { python3 -B -I "$U/bootstrap/migrate.py" --url "$URL" --ca "$CA" --user migrator --password-file "$S/os_migrator_password" "$@"; }

# peak memory sampler (MiB of the opensearch container, every 5 s)
CID=$(D ps -q opensearch); PEAK=$TMP/peak; echo 0 >"$PEAK"
( while sleep 5; do v=$(docker stats --no-stream --format '{{.MemUsage}}' "$CID" 2>/dev/null | awk '{u=$1; gsub(/[0-9.]/,"",u); n=$1+0; if (u=="GiB") n*=1024; printf "%d", n}'); [ "${v:-0}" -gt "$(cat "$PEAK")" ] && echo "$v" >"$PEAK"; done ) >/dev/null 2>&1 &
SAMPLER=$!
NODE0=$(docker inspect -f '{{.State.StartedAt}} {{.RestartCount}}' "$CID" 2>/dev/null); echo "node container after bring-up: $NODE0"
# ---- settings read-back (one table, shared with the hermetic check)
req monitor GET "/_nodes/settings?flat_settings=true" >/dev/null; cp "$TMP/out" "$TMP/nodes.json"
BEH=" plugins.security.disabled plugins.security.allow_default_init_securityindex plugins.security.allow_unsafe_democertificates plugins.security.ssl.http.enabled plugins.security.ssl.http.clientauth_mode plugins.security.ssl.http.enabled_protocols "
HIDDEN=" plugins.security.ssl.http.pemcert_filepath plugins.security.ssl.http.pemkey_filepath plugins.security.ssl.http.pemtrustedcas_filepath plugins.security.ssl.transport.pemcert_filepath plugins.security.ssl.transport.pemkey_filepath plugins.security.ssl.transport.pemtrustedcas_filepath plugins.security.authcz.admin_dn plugins.security.restapi.roles_enabled "
STATIC=" plugins.security.ssl.transport.enforce_hostname_verification plugins.security.ssl.transport.enabled_protocols plugins.security.check_snapshot_restore_write_privileges "
while IFS=$'\t' read -r k v; do
  case $k in ''|'#'*) continue;; esac
  case $k in env.*|compose.*) continue;; esac  # container environment: pinned in the compose check, proven by the JVM below
  if [[ $BEH == *" $k "* ]]; then continue; fi
  if [[ $HIDDEN == *" $k "* ]]; then continue; fi  # plugins.security.* is hidden from _nodes/settings: proven by the TLS, admin-cert and REST-API probes
  if [[ $STATIC == *" $k "* ]]; then echo "NOTE $k=$v is not observable on a single node (checked statically only)"; continue; fi
  got=$(python3 -I - "$TMP/nodes.json" "$k" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for n in d["nodes"].values():
    v = n["settings"].get(sys.argv[2])
    print("<absent>" if v is None else ",".join(v) if isinstance(v, list) else str(v).lower() if str(v).lower() in ("true", "false") else v)
PY
)
  chk "setting $k" "$got" "$v"
done < "$U/conf/settings.table"
# ---- auth and TLS behaviour
chk "anonymous request is 401" "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" "$URL/")" 401
curl -s -o /dev/null --max-time 5 "http://127.0.0.1:$PORT/"; rc=$?
case $rc in 52|56|35) ok "plain HTTP is refused (curl rc $rc: the TLS port rejects a cleartext request)";; *) ko "plain HTTP probe rc $rc (0 = answered, 7 = nothing listening, 28 = timeout): not a refusal";; esac
tlsv() { python3 -I - "$PORT" "$CA" "$1" <<'PY'
import socket, ssl, sys
v = {"1.3": ssl.TLSVersion.TLSv1_3, "1.2": ssl.TLSVersion.TLSv1_2}[sys.argv[3]]
c = ssl.create_default_context(cafile=sys.argv[2]); c.minimum_version = c.maximum_version = v
try:
    with socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5) as s, c.wrap_socket(s, server_hostname="localhost") as t: print(t.version())
except (ssl.SSLError, OSError): print("refused")
PY
}
chk "TLS 1.3 is served" "$(tlsv 1.3)" TLSv1.3
chk "TLS 1.2 is served" "$(tlsv 1.2)" TLSv1.2
tlsold() { python3 -I - "$PORT" "$CA" <<'PY'
import socket, ssl, sys
try:
    c = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT); c.load_verify_locations(sys.argv[2]); c.check_hostname = False
    c.set_ciphers("ALL:@SECLEVEL=0"); c.minimum_version = ssl.TLSVersion.TLSv1; c.maximum_version = ssl.TLSVersion.TLSv1_1
except (ValueError, ssl.SSLError) as e:
    print("skip local client cannot speak TLS 1.0/1.1: %s" % e); sys.exit()
try:
    with socket.create_connection(("127.0.0.1", int(sys.argv[1])), timeout=5) as s, c.wrap_socket(s) as t: print("accepted " + str(t.version()))
except ssl.SSLError as e:
    m = str(e).lower(); print("refused" if ("protocol version" in m or "alert" in m or "wrong version" in m) else "skip local handshake failure: %s" % e)
except OSError as e: print("error %s" % e)
PY
}
r11=$(tlsold); case $r11 in refused) ok "TLS 1.0/1.1 is refused by the server (protocol-version alert)";; skip*) skip "TLS 1.0/1.1 refusal NOT proven: $r11";; *) ko "TLS 1.0/1.1 probe: $r11";; esac
curl -s -o /dev/null --max-time 5 "$URL/"; rc=$?; chk "an unverified client (no CA) is refused by curl (rc 60)" "$rc" 60
chk "default admin:admin is refused" "$(printf 'user = "admin:admin"\n' | curl -s -K - -o /dev/null -w '%{http_code}' --cacert "$CA" "$URL/")" 401
chk "client-certificate login (CN=monitor) works" "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" --cert "$S/os_monitor_cert" --key "$S/os_monitor_key" "$URL/_cluster/health")" 200
chk "app_rw login works with a password made of & ' \\ \$ \" and a space" "$(req app_rw GET /_cluster/health)" 403
chk "config.yml: anonymous auth is off (cluster health without credentials)" "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" "$URL/_cluster/health")" 401
req app_rw GET "/_plugins/_security/authinfo" >/dev/null
if grep -q '"user_name":"app_rw"' "$TMP/out"; then ok "app_rw authenticates as app_rw"; else ko "app_rw did not authenticate: $(head -c 200 "$TMP/out")"; fi
# ---- the pinned permission set: every role, mapping and user read back through the security API with the admin certificate
adm() { curl -sS --max-time 20 --cacert "$CA" --cert "$S/os_secadmin_cert" --key "$S/os_secadmin_key" "$URL$1" -o "$2" -w '%{http_code}'; }
for e in roles rolesmapping internalusers; do chk "security API $e readable with the admin certificate" "$(adm "/_plugins/_security/api/$e" "$TMP/sec_$e.json")" 200; done
chk "whoami with the admin certificate" "$(adm /_plugins/_security/whoami "$TMP/who_admin.json")" 200
chk "whoami with the monitor certificate" "$(curl -sS --max-time 20 --cacert "$CA" --cert "$S/os_monitor_cert" --key "$S/os_monitor_key" "$URL/_plugins/_security/whoami" -o "$TMP/who_mon.json" -w '%{http_code}')" 200
python3 -I - "$U/conf/permissions.json" "$TMP" >"$TMP/perm.out" 2>&1 <<'PY'
import json, sys
t = json.load(open(sys.argv[1])); d = sys.argv[2]
L = lambda n: json.load(open("%s/%s.json" % (d, n)))
roles, maps, users, wa, wm = L("sec_roles"), L("sec_rolesmapping"), L("sec_internalusers"), L("who_admin"), L("who_mon")
bad, got = [], {}
for n, r in roles.items():
    if r.get("static"):
        continue  # built-in roles shipped by the plugin, allowlisted by the flag the API itself sets
    if r.get("tenant_permissions") or any(x.get(k) for x in r.get("index_permissions", []) for k in ("dls", "fls", "masked_fields")):
        bad.append("role %s carries tenant / dls / fls / masking permissions" % n)
    got[n] = {"cluster": sorted(r.get("cluster_permissions", [])), "index": sorted([sorted(x["index_patterns"]), sorted(x["allowed_actions"])] for x in r.get("index_permissions", []))}
for n in sorted(set(got) | set(t["roles"])):
    if n not in got: bad.append("role %s is MISSING from the cluster" % n)
    elif n not in t["roles"]: bad.append("role %s is EXTRA on the cluster" % n)
    elif got[n] != t["roles"][n]:
        gc, tc = set(got[n]["cluster"]), set(t["roles"][n]["cluster"])
        gi = {(tuple(p), a) for p, ac in got[n]["index"] for a in ac}; ti = {(tuple(p), a) for p, ac in t["roles"][n]["index"] for a in ac}
        bad.append("role %s differs: cluster extra %s missing %s; index extra %s missing %s" % (n, sorted(gc - tc), sorted(tc - gc), sorted(gi - ti), sorted(ti - gi)))
gm = {n: m for n, m in maps.items() if not roles.get(n, {}).get("static")}
if {n: m.get("users") for n, m in gm.items()} != t["mappings"]: bad.append("role mappings differ: %s vs %s" % ({n: m.get("users") for n, m in gm.items()}, t["mappings"]))
for n, m in gm.items():
    if m.get("backend_roles") or m.get("hosts") or m.get("and_backend_roles"): bad.append("mapping %s carries backend_roles / hosts" % n)
if sorted(users) != sorted(t["users"]): bad.append("internal users differ: %s vs %s" % (sorted(users), sorted(t["users"])))
for n, u in users.items():
    if u.get("backend_roles") or u.get("attributes"): bad.append("user %s carries backend_roles / attributes" % n)
if wa.get("is_admin") is not True or "".join(wa.get("dn", "").split()) != t["admin_dn"][0]: bad.append("admin certificate whoami: %s" % wa)
if wm.get("is_admin") is not False: bad.append("the monitor certificate is an admin: %s" % wm)
print("\n".join(bad) or "equal")
sys.exit(1 if bad else 0)
PY
pr=$?; chk "roles, role mappings, users and admin DN equal conf/permissions.json (set equality, both directions)" "$pr" 0; [ "$pr" -eq 0 ] || sed 's/^/  /' "$TMP/perm.out"
# ---- migrations
mig >"$TMP/mig.out" 2>&1; chk "migrations apply (rc)" "$?" 0
chk "migrations are idempotent (second run applies nothing)" "$(mig 2>&1 | grep -c applied)" 0
# ---- role limits by attempting the forbidden action
chk "ro cannot index" "$(req app_ro POST /app-orders/_doc '{"order_no":"zz"}')" 403
chk "rw cannot delete an index" "$(req app_rw DELETE /app-orders-000001)" 403
chk "rw cannot create an index" "$(req app_rw PUT /app-orders-000777)" 403
chk "rw cannot put a template" "$(req app_rw PUT /_index_template/evil '{"index_patterns":["x*"],"template":{}}')" 403
chk "migrator cannot drop the ledger index" "$(req migrator DELETE /os_migrations)" 403
chk "migrator cannot use a wildcard delete (destructive_requires_name)" "$(req migrator DELETE '/app-*')" 400
chk "migrator cannot read the security configuration" "$(req migrator GET /_plugins/_security/api/internalusers)" 403
chk "monitor cannot read documents" "$(req monitor POST /app-orders/_search '{"size":1}')" 403
chk "monitor cannot write" "$(req monitor PUT /app-orders-000778)" 403
chk "snapshot cannot index" "$(req snapshot POST /app-orders/_doc '{"order_no":"zz"}')" 403
chk "snapshot cannot register a repository" "$(req snapshot PUT /_snapshot/evil '{"type":"fs","settings":{"location":"/usr/share/opensearch/snapshots/evil"}}')" 403
chk "auto_create_index allowlist: an unknown index is not created by an index request" "$(req migrator POST /rogue-index/_doc '{"a":1}')" 403
# ---- query gate
python3 -I "$U/gates/query_gate.py" --url "$URL" --ca "$CA" --rw app_rw "$S/os_app_rw_password" --ro app_ro "$S/os_app_ro_password" --admin migrator "$S/os_migrator_password" >"$TMP/gate.out" 2>&1
GR=$?; tail -n 3 "$TMP/gate.out"; chk "query gate (rc)" "$GR" 0
# ---- snapshot -> restore into a renamed index -> count + checksum
chk "snapshot is taken by the snapshot user" "$(req snapshot PUT '/_snapshot/fs-local/drill1?wait_for_completion=true' '{"indices":"app-orders-*","include_global_state":false}')" 200
chk "restore into a renamed index" "$(req snapshot POST '/_snapshot/fs-local/drill1/_restore?wait_for_completion=true' '{"indices":"app-orders-000001","rename_pattern":"app-orders-(.+)","rename_replacement":"restore-orders-$1","include_aliases":false,"include_global_state":false}')" 200
python3 -I "$U/gates/restore_drill.py" --url "$URL" --ca "$CA" --user snapshot --password-file "$S/os_snapshot_password" --source app-orders-000001 --restored restore-orders-000001 >"$TMP/drill.out" 2>&1
DR=$?; cat "$TMP/drill.out"; chk "restored count and sha256 match the source" "$DR" 0
# ---- metrics
# ---- query time limits (search.default_search_timeout 30s soft, search.cancel_after_time_interval 60s hard). NEVER EXECUTED when written:
# these lines have not been run against a live node; the first owner-run lane is their first run.
req monitor GET "/_cluster/settings?include_defaults=true&flat_settings=true&filter_path=*.search.default_search_timeout,*.search.cancel_after_time_interval" >/dev/null
chk "effective search.default_search_timeout is 30s (cluster view, not only the node file)" "$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(next((d[b][k] for b in ("transient","persistent","defaults") for k in d.get(b,{}) if k=="search.default_search_timeout"), "absent"))' "$TMP/out")" 30s
chk "effective search.cancel_after_time_interval is 60s" "$(python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1])); print(next((d[b][k] for b in ("transient","persistent","defaults") for k in d.get(b,{}) if k=="search.cancel_after_time_interval"), "absent"))' "$TMP/out")" 60s
# a plain search is untouched by the limits
plain_code=$(req app_ro POST "/app-orders/_search" '{"size":1}'); chk "an ordinary search still answers 200" "$plain_code" 200
chk "an ordinary search is not timed out" "$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("timed_out"))' "$TMP/out")" False
# a deliberately slow search under a per-request 1ms timeout AND a 1ms cancel. NEVER EXECUTED. Painless caps the CUMULATIVE statements of all loops of one
# script run (CompilerSettings.maxLoopCounter, default 1,000,000, in the OpenSearch source), so the loop below stays far under that cap (200000 iterations per
# document): a loop past the cap would fail at once with a script_exception, which is NOT a cut. Slow = that loop on every document of the seeded index.
# ONLY three outcomes pass: HTTP 200 with timed_out true (soft); an error whose type chain holds task_cancelled_exception (hard cancel); or HTTP 200 with
# timed_out false but _shards.failures[].reason.type task_cancelled_exception (the cancel hit the shards, the coordinator still answered 200). Anything else,
# a script_exception above all, is RED and its body is printed. The third shape is not seen on a live node yet: owner-run, NEVER EXECUTED.
slow='{"size":1,"timeout":"1ms","query":{"script_score":{"query":{"match_all":{}},"script":{"source":"long x=0; for (int i=0;i<200000;i++){x+=i;} return x>0?1:0;"}}}}'
slow_code=$(req app_ro POST "/app-orders/_search?cancel_after_time_interval=1ms" "$slow")
slow_verdict=$(python3 -I -c 'import json,sys
code=sys.argv[2]
try: d=json.load(open(sys.argv[1]))
except Exception: d={}
def types(v):
    if isinstance(v, dict):
        for k, x in v.items():
            if k == "type" and isinstance(x, str): yield x
            else: yield from types(x)
    elif isinstance(v, list):
        for x in v: yield from types(x)
t = set(types(d.get("error", {})))
sf = set(types((d.get("_shards") or {}).get("failures") or []))
if code == "200" and d.get("timed_out") is True: print("cut-soft")
elif code != "200" and "task_cancelled_exception" in t and "script_exception" not in t: print("cut-hard")
elif code == "200" and d.get("timed_out") is False and "task_cancelled_exception" in sf and "script_exception" not in sf: print("cut-shard")
else: print("RED")' "$TMP/out" "$slow_code")
case $slow_verdict in cut-soft|cut-hard|cut-shard) ok "a slow search with a 1ms bound is cut ($slow_verdict)";; *) ko "a slow search with a 1ms bound is NOT cut as documented (HTTP $slow_code): $(head -c 600 "$TMP/out")";; esac
echo "slow search answered HTTP $slow_code"
sleep 6; curl -s "http://127.0.0.1:$EPORT/metrics" >"$TMP/metrics.txt"
chk "exporter reports elasticsearch_clusterinfo_up 1" "$(grep -c '^elasticsearch_clusterinfo_up{.*} 1$' "$TMP/metrics.txt")" 1
while read -r m _; do case $m in ''|'#'*) continue;; esac
  if grep -q "^${m}[{ ]" "$TMP/metrics.txt"; then ok "metric $m present"; else ko "metric $m ABSENT from the scrape"; fi
done < "$U/observability/required-metrics.txt"
# ---- migration runner under stress, on a scratch copy of the unit
W=$TMP/w; mkdir -p "$W/migrations" "$W/schemas"; cp "$U"/migrations/*.json "$W/migrations/"; cp "$U"/schemas/*.json "$W/schemas/"
mig --dir "$W/migrations" --after-lock "$TMP/lock.ready" --hold 6 >"$TMP/a.out" 2>&1 &
APID=$!
for _ in $(seq 1 100); do [ -e "$TMP/lock.ready" ] && break; sleep 0.1; done
[ -e "$TMP/lock.ready" ] || ko "migrator A never signalled the lock"
mig --dir "$W/migrations" >"$TMP/b.out" 2>&1; chk "a second migrator while the lock is held exits 3" "$?" 3
wait "$APID"; chk "the lock holder finishes cleanly" "$?" 0
mig --dir "$W/migrations" >/dev/null 2>&1; chk "after the lock is released a migrator runs" "$?" 0
printf '%s\n' '{"description":"scratch","ops":[{"method":"PUT","path":"/app-scratch-1","body":{}}]}' >"$W/migrations/0008_scratch_index.json"
mig --dir "$W/migrations" >/dev/null 2>&1; chk "scratch index migration applies" "$?" 0
for i in 1 2 3 4 5; do req migrator PUT "/app-scratch-1/_doc/$i?refresh=true" '{}' >/dev/null; done
printf '%s\n' '{"description":"drop scratch","destructive":true,"guard":{"index":"app-scratch-1","max_docs":2},"ops":[{"method":"DELETE","path":"/app-scratch-1"}]}' >"$W/migrations/0009_drop_scratch.json"
mig --dir "$W/migrations" >/dev/null 2>&1; chk "DELETE without --destructive is refused (exit 5)" "$?" 5
mig --dir "$W/migrations" --destructive >"$TMP/g.out" 2>&1; chk "--destructive without --expect-docs is refused (exit 5)" "$?" 5
mig --dir "$W/migrations" --destructive --expect-docs 2 >/dev/null 2>&1; chk "DELETE above the document-count guard is refused (exit 5)" "$?" 5
mig --dir "$W/migrations" --destructive --expect-docs 100 >/dev/null 2>&1; chk "DELETE above guard.max_docs is refused even with a larger --expect-docs (exit 5)" "$?" 5
chk "the guarded index is still there" "$(req migrator GET /app-scratch-1/_count)" 200
printf '%s\n' '{"description":"drop scratch","destructive":true,"guard":{"index":"app-scratch-1","max_docs":10},"ops":[{"method":"DELETE","path":"/app-scratch-1"}]}' >"$W/migrations/0009_drop_scratch.json"
mig --dir "$W/migrations" --destructive --expect-docs 10 >/dev/null 2>&1; chk "DELETE within the guard succeeds" "$?" 0
chk "the index is gone" "$(req migrator GET /app-scratch-1/_count)" 404
wf() { printf '%s\n' "$2" >"$W/migrations/$1"; }
wf 0010_x.json '{"description":"guard on a missing index","destructive":true,"guard":{"index":"app-scratch-9","max_docs":100},"ops":[{"method":"DELETE","path":"/app-scratch-9"}]}'
mig --dir "$W/migrations" --destructive --expect-docs 100 >"$TMP/g.out" 2>&1; chk "W1: a count that answers 404 is a refusal, not a pass (exit 5)" "$?" 5
rm -f "$W/migrations/0010_x.json"
wf 0010_scratch2_index.json '{"description":"scratch2","ops":[{"method":"PUT","path":"/app-scratch-2","body":{}},{"method":"PUT","path":"/app-orders-scratch3","body":{}}]}'
wf 0011_scratch2_field.json '{"description":"add a field","ops":[{"method":"PUT","path":"/app-scratch-2/_mapping","body":{"properties":{"f1":{"type":"keyword"}}}}]}'
mig --dir "$W/migrations" >/dev/null 2>&1; chk "an index create and an ADD-field mapping change apply" "$?" 0
wf 0012_x.json '{"description":"guard names another index","destructive":true,"guard":{"index":"app-orders-000001","max_docs":100},"ops":[{"method":"DELETE","path":"/app-scratch-2"}]}'
mig --dir "$W/migrations" --destructive --expect-docs 100 >"$TMP/g.out" 2>&1; chk "W1: a guard naming another index is refused (exit 5)" "$?" 5
chk "W1: the index whose guard named another still exists" "$(req migrator GET /app-scratch-2/_count)" 200
rm -f "$W/migrations/0012_x.json"
wf 0012_retype.json '{"description":"retype","ops":[{"method":"PUT","path":"/app-scratch-2/_mapping","body":{"properties":{"f1":{"type":"text"}}}}]}'
mig --dir "$W/migrations" >"$TMP/retype.out" 2>&1; chk "retyping an existing field is refused (exit 5)" "$?" 5
rm -f "$W/migrations/0012_retype.json"
wf 0012_lower.json '{"description":"lower replicas","ops":[{"method":"PUT","path":"/app-scratch-2/_settings","body":{"index":{"number_of_replicas":0}}}]}'
mig --dir "$W/migrations" >/dev/null 2>&1; chk "lowering number_of_replicas needs the destructive mode (exit 5)" "$?" 5
rm -f "$W/migrations/0012_lower.json"
wf 0012_reindex.json '{"description":"reindex onto an existing index","ops":[{"method":"POST","path":"/_reindex","body":{"source":{"index":"app-orders-scratch3"},"dest":{"index":"app-orders-000001"}}}]}'
mig --dir "$W/migrations" >/dev/null 2>&1; chk "a reindex whose destination exists needs the destructive mode (exit 5)" "$?" 5
rm -f "$W/migrations/0012_reindex.json"
# ---- B2 B3 B5 B6 and the ISM attachment, against the real cluster
chk "B2: an app role cannot rewrite the role mapping (403)" "$(req app_rw PUT /_plugins/_security/api/rolesmapping/all_access '{"users":["app_rw"]}')" 403
chk "B2: the migrator cannot read the security REST API (403)" "$(req migrator GET /_plugins/_security/api/roles)" 403
N0=$(req monitor GET /app-orders-000001/_count >/dev/null; req snapshot GET /app-orders-000001/_count >/dev/null; grep -o '"count":[0-9]*' "$TMP/out")
chk "B3: the snapshot role cannot delete an index (403)" "$(req snapshot DELETE /app-orders-000001)" 403
chk "B3: the snapshot role cannot close an index (403)" "$(req snapshot POST /app-orders-000001/_close)" 403
chk "B3: the snapshot role cannot create an app index (403)" "$(req snapshot PUT /app-scratch-snap '{}')" 403
chk "B3: restoring over a live index is refused (403)" "$(req snapshot POST '/_snapshot/fs-local/drill1/_restore?wait_for_completion=true' '{"indices":"app-orders-000001","include_global_state":false}')" 403
req snapshot GET /app-orders-000001/_count >/dev/null; chk "B3: the live index is intact after the refusals" "$(grep -o '"count":[0-9]*' "$TMP/out")" "$N0"
chk "B1: the first index is attached to the pinned policy by the plugin (no manual attach)" "$(for _ in $(seq 1 45); do req migrator GET /_plugins/_ism/explain/app-orders-000001 >/dev/null; grep -q '"policy_id":"app-orders-lifecycle"' "$TMP/out" && { echo attached; break; }; sleep 2; done)" attached
printf 'ISM explain: %s\n' "$(head -c 400 "$TMP/out")"
chk "B1: the node log holds no plugin denial of indices:admin/opensearch/ism/managedindex" "$(D logs opensearch 2>&1 | grep -c "Insufficient permissions for the referenced index \[Action \[indices:admin/opensearch/ism/managedindex")" 0
chk "B1: a rollover creates the next index" "$(curl -sS --max-time 30 --cacert "$CA" --cert "$S/os_secadmin_cert" --key "$S/os_secadmin_key" -X POST "$URL/app-orders/_rollover" -o "$TMP/out" -w '%{http_code}')" 200
req migrator GET "/app-orders-*/_alias/app-orders" >/dev/null; echo "alias after rollover: $(head -c 300 "$TMP/out")"
chk "B1: the rollover alias now writes to 000002" "$(python3 -I -c "
import json,sys
d=json.load(open(sys.argv[1]))
print(','.join(sorted(i for i,m in d.items() if m['aliases']['app-orders'].get('is_write_index') is True)))" "$TMP/out")" app-orders-000002
chk "B1: the index made by the rollover is managed by the pinned policy (plugin attach, polled)" "$(for _ in $(seq 1 45); do req migrator GET /_plugins/_ism/explain/app-orders-000002 >/dev/null; grep -q '"policy_id":"app-orders-lifecycle"' "$TMP/out" && { echo attached; break; }; sleep 2; done)" attached
NX=$(printf '%04d' $(( $(find "$W/migrations" -name '*.json' | wc -l) + 1 )))
wf "${NX}_x.json" '{"description":"x","ops":[{"method":"PUT","path":"/app-orders-000002/_settings","body":{"index":{"refresh_interval":"-1"}}}]}'
mig --dir "$W/migrations" >"$TMP/b2.out" 2>&1; chk "B2: refresh_interval -1 is refused by the migration gate (exit 2)" "$?" 2
chk "B2: the refusal names the setting" "$(grep -c 'index.refresh_interval' "$TMP/b2.out")" 1
rm -f "$W/migrations/${NX}_x.json"
req app_rw PUT "/app-orders-000002/_doc/probe1" '{"order_no":"probe1","status":"new","customer_id":"c","currency":"USD","total_cents":1,"created_at":"2026-01-01T00:00:00Z"}' >/dev/null; sleep 7
chk "B2: a newly indexed document is searchable (refresh interval untouched)" "$(req app_ro GET '/app-orders-000002/_count' >/dev/null; grep -o '"count":[0-9]*' "$TMP/out")" '"count":1'
[ -n "${OS_DEBUG:-}" ] && { req migrator GET /_plugins/_ism/policies/app-orders-lifecycle >/dev/null; head -c 900 "$TMP/out"; echo; req migrator GET "/_cluster/settings?include_defaults=true&flat_settings=true&filter_path=*.plugins.index_state_management*" >/dev/null; head -c 1500 "$TMP/out"; echo; D logs --tail 400 opensearch 2>&1 | grep -i "ism\|index_state\|managed" | tail -15; }
req migrator GET /_plugins/_ism/policies/app-orders-lifecycle >/dev/null; SEQ0=$(grep -o '"_seq_no":[0-9]*' "$TMP/out")
req migrator GET /_index_template/app-orders >/dev/null; TPL0=$(cksum <"$TMP/out")
wf 0012_shadow.json '{"description":"shadow","ops":[{"method":"PUT","path":"/_index_template/app-orders","body":{"index_patterns":["app-*"],"priority":100,"composed_of":["app-orders-settings"],"template":{"settings":{"index":{"number_of_shards":1}}}}}]}'
mig --dir "$W/migrations" >"$TMP/b5.out" 2>&1; chk "B5: a template widening index_patterns is refused (exit 2)" "$?" 2
wf 0012_shadow.json '{"description":"blocks","ops":[{"method":"PUT","path":"/_component_template/app-orders-settings","body":{"template":{"settings":{"index":{"blocks":{"read_only":true}}}}}}]}'
mig --dir "$W/migrations" >/dev/null 2>&1; chk "B5: a hidden settings key in a component template is refused (exit 2)" "$?" 2
wf 0012_shadow.json '{"description":"drop a field","ops":[{"method":"PUT","path":"/_component_template/app-orders-mappings","body":{"template":{"mappings":{"dynamic":"strict","properties":{"only_this":{"type":"keyword"}}}}}}]}'
mig --dir "$W/migrations" >"$TMP/b5.out" 2>&1; chk "B5: a mappings replace that drops fields needs the destructive lane (exit 5)" "$?" 5
req migrator GET /_index_template/app-orders >/dev/null; chk "B5: the template is unchanged after the refusals" "$(cksum <"$TMP/out")" "$TPL0"
wf 0012_shadow.json '{"description":"renamed delete","ops":[{"method":"PUT","path":"/_plugins/_ism/policies/app-orders-lifecycle","body":{"policy":{"default_state":"hot","states":[{"name":"hot","actions":[],"transitions":[{"state_name":"reaper"}]},{"name":"reaper","actions":[{"delete":{}}],"transitions":[]}],"ism_template":[{"index_patterns":["app-orders-*"],"priority":100}]}}}]}'
mig --dir "$W/migrations" >"$TMP/b6.out" 2>&1; chk "B6: a policy that deletes at once through a renamed state needs the destructive lane (exit 5)" "$?" 5
req migrator GET /_plugins/_ism/policies/app-orders-lifecycle >/dev/null; chk "B6: the policy is unchanged" "$(grep -o '"_seq_no":[0-9]*' "$TMP/out")" "$SEQ0"
rm -f "$W/migrations/0012_shadow.json"
# B4: alias remove / write-index move, readers keep their 200
wf 0012_alias.json '{"description":"alias","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"add":{"index":"app-orders-scratch3","alias":"app-orders-scal","is_write_index":true}}]}}]}'
mig --dir "$W/migrations" >/dev/null 2>&1; chk "B4: adding an alias applies" "$?" 0
wf 0013_alias_rm.json '{"description":"rm","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"remove":{"index":"app-orders-scratch3","alias":"app-orders-scal"}}]}}]}'
mig --dir "$W/migrations" >/dev/null 2>&1; chk "B4: removing an alias needs the destructive lane (exit 5)" "$?" 5
chk "B4: readers still get 200 through the alias" "$(req app_ro GET /app-orders-scal/_count)" 200
rm -f "$W/migrations/0013_alias_rm.json"
wf 0013_alias_g.json '{"description":"rm with a foreign guard","destructive":true,"guard":{"index":"app-orders-000001","max_docs":100},"ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"remove":{"index":"app-orders-scratch3","alias":"app-orders-scal"}}]}}]}'
mig --dir "$W/migrations" --destructive --expect-docs 100 >/dev/null 2>&1; chk "W1: an alias removal whose guard names another object is refused (exit 5)" "$?" 5
chk "W1: the alias survived the foreign guard" "$(req app_ro GET /app-orders-scal/_count)" 200
rm -f "$W/migrations/0013_alias_g.json"
wf 0013_alias_mv.json '{"description":"mv","ops":[{"method":"POST","path":"/_aliases","body":{"actions":[{"add":{"index":"app-orders-scratch3","alias":"app-orders-scal","is_write_index":false}}]}}]}'
mig --dir "$W/migrations" >/dev/null 2>&1; chk "B4: moving the write index away needs the destructive lane (exit 5)" "$?" 5
rm -f "$W/migrations/0013_alias_mv.json"
printf '%s\n' '{"description":"half","ops":[{"method":"PUT","path":"/app-scratch-3","body":{}},{"method":"PUT","path":"/app-scratch-3/_mapping","body":{"properties":{"x":{"type":"date","format":"not_a_format"}}}}]}' >"$W/migrations/0013_half_failed.json"
mig --dir "$W/migrations" >"$TMP/half.out" 2>&1; chk "a migration failing halfway exits 1" "$?" 1
chk "its first op stays applied (nothing is transactional)" "$(req migrator GET /app-scratch-3/_count)" 200
req migrator GET /app-scratch-3/_mapping >/dev/null; chk "its second op did not land" "$(grep -c '"x"' "$TMP/out")" 0
mig --dir "$W/migrations" >/dev/null 2>&1; chk "the next run refuses the DIRTY file (exit 6)" "$?" 6
req migrator POST /os_migrations/_refresh >/dev/null; chk "ledger doc 0013 readable" "$(req migrator GET /os_migrations/_doc/0013)" 200
if grep -Eq "\"status\": ?\"started\"" "$TMP/out"; then ok "ledger shows 0013 as started"; else ko "ledger lost the dirty state: $(head -c 300 "$TMP/out")"; fi
printf '%s\n' '{"description":"half, fixed","ops":[{"method":"PUT","path":"/app-scratch-3","body":{},"ignore_error_types":["resource_already_exists_exception"]},{"method":"PUT","path":"/app-scratch-3/_mapping","body":{"properties":{"x":{"type":"keyword"}}}}]}' >"$W/migrations/0013_half_failed.json"
mig --dir "$W/migrations" --retry-dirty >/dev/null 2>&1; chk "--retry-dirty re-runs the repaired file (exit 0)" "$?" 0
sed -i.bak 's/orders settings/ORDERS/; s/"description": "component template: settings and analysis for orders"/"description": "edited"/' "$W/migrations/0001_orders_settings_component.json"; rm -f "$W/migrations/"*.bak
mig --dir "$W/migrations" >/dev/null 2>&1; chk "an edited applied file is refused (checksum drift, exit 4)" "$?" 4
mig --unlock >/dev/null 2>&1; chk "--unlock is idempotent" "$?" 0
chk "the node container was never restarted (StartedAt and RestartCount unchanged since bring-up)" "$(docker inspect -f '{{.State.StartedAt}} {{.RestartCount}}' "$CID" 2>/dev/null)" "$NODE0"
if [ -n "${OS_LIVE_IDLE:-}" ]; then echo "idle ${OS_LIVE_IDLE}s after the rollover (the node must stay up)"; sleep "$OS_LIVE_IDLE"; chk "the node is still healthy after the idle period" "$(req monitor GET /_cluster/health)" 200; fi
printf 'peak memory over the run: %s MiB (limit %s)\n' "$(cat "$PEAK")" "$(grep '^compose.opensearch.mem_limit' "$U/conf/settings.table" | cut -f2)"
[ "$FAILN" -eq 0 ] || dump
echo "live: $PASS PASS, $FAILN FAIL, $SKIPN SKIP"
[ "$FAILN" -eq 0 ] && { echo "FAIL 0"; exit 0; } || exit 1
