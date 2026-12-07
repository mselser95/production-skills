#!/usr/bin/env bash
# opensearch-live.sh - needs Docker; NOT run in CI. Brings the module's single-node stack up in its OWN compose project (unique name),
# shellcheck disable=SC2015,SC2016,SC2181  # ok/ko never fail, so A && B || C is an if/else here; the JSON bodies are single-quoted on purpose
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
PASS=0; FAILN=0
ok() { PASS=$((PASS + 1)); printf 'PASS %s\n' "$1"; }
ko() { FAILN=$((FAILN + 1)); printf 'FAIL %s\n' "$1"; }
chk() { if [ "$2" = "$3" ]; then ok "$1"; else ko "$1 (got '$2', want '$3')"; fi; }
for t in docker curl python3 openssl; do command -v "$t" >/dev/null || { echo "FAIL missing tool $t"; exit 1; }; done
TMP=$(mktemp -d "${TMPDIR:-/tmp}/os-live.XXXXXX"); chmod 0700 "$TMP"
PROJ="osl$$$(date +%s | tail -c 5)"; export OS_PROJECT=$PROJ OS_SECRETS_DIR=$TMP/sec OS_SNAPSHOT_DIR=$TMP/snap OS_PORT="" OS_EXPORTER_PORT=""
mkdir -p "$TMP/sec" "$TMP/snap" "$TMP/w"; chmod 0777 "$TMP/snap"
D() { dc "$PROJ" --obs "$@"; }
cleanup() { D down -v --remove-orphans >/dev/null 2>&1; rm -rf "$TMP"; }
trap cleanup EXIT
dump() { echo "--- container state"; D ps -a 2>&1 | tail -8; D logs --tail 25 opensearch 2>&1 | grep -v WARNING | tail -15; }
die() { echo "FAIL $1"; dump; exit 1; }

# a password with every troublesome character, for app_rw (tls-init keeps an existing file)
printf '%s' "p&ss'w\\o\$r\"d x" > "$TMP/sec/os_app_rw_password"; chmod 0400 "$TMP/sec/os_app_rw_password"
bash "$U/bootstrap/security-init.sh" "$TMP/sec" >/dev/null 2>"$TMP/init.err" || { cat "$TMP/init.err"; die "security-init"; }
S=$TMP/sec; CA=$S/os_ca
D up -d opensearch >"$TMP/up.log" 2>&1 || { cat "$TMP/up.log"; die "compose up"; }
D run --rm -T securityadmin >"$TMP/sa.log" 2>&1 || { tail -5 "$TMP/sa.log"; die "securityadmin"; }
D up -d --wait opensearch exporter >"$TMP/up2.log" 2>&1 || { tail -5 "$TMP/up2.log"; die "node never became healthy"; }
PORT=$(D port opensearch 9200 | head -1 | sed 's/.*://'); EPORT=$(D port exporter 9114 | head -1 | sed 's/.*://')
URL=https://127.0.0.1:$PORT
ok "stack up (project $PROJ, TLS on $PORT)"
# req USER METHOD PATH [BODY]: prints the HTTP status, body in $TMP/out
req() { local u=$1 m=$2 p=$3 b=${4:-}; if [ -n "$b" ]; then os_curl "$u" "$S/os_${u}_password" "$CA" "$URL$p" -X "$m" -H 'content-type: application/json' -d "$b" -o "$TMP/out" -w '%{http_code}'; else os_curl "$u" "$S/os_${u}_password" "$CA" "$URL$p" -X "$m" -o "$TMP/out" -w '%{http_code}'; fi; }
mig() { python3 -I "$U/bootstrap/migrate.py" --url "$URL" --ca "$CA" --user migrator --password-file "$S/os_migrator_password" "$@"; }

# ---- settings read-back (one table, shared with the hermetic check)
req monitor GET "/_nodes/settings?flat_settings=true" >/dev/null; cp "$TMP/out" "$TMP/nodes.json"
BEH=" plugins.security.disabled plugins.security.allow_default_init_securityindex plugins.security.allow_unsafe_democertificates plugins.security.ssl.http.enabled plugins.security.ssl.http.clientauth_mode plugins.security.ssl.http.enabled_protocols "
STATIC=" plugins.security.ssl.transport.enforce_hostname_verification plugins.security.ssl.transport.enabled_protocols plugins.security.check_snapshot_restore_write_privileges "
while IFS=$'\t' read -r k v; do
  case $k in ''|'#'*) continue;; esac
  if [[ $BEH == *" $k "* ]]; then continue; fi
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
curl -s -o /dev/null --max-time 5 "http://127.0.0.1:$PORT/"; [ $? -ne 0 ] && ok "plain HTTP is refused" || ko "plain HTTP answered"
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
echo | timeout 8 openssl s_client -connect "127.0.0.1:$PORT" -tls1_1 -CAfile "$CA" >/dev/null 2>&1; [ $? -ne 0 ] && ok "TLS 1.1 is refused (a local refusal by an old client also passes: see README limits)" || ko "TLS 1.1 accepted"
curl -s -o /dev/null --max-time 5 "$URL/"; [ $? -ne 0 ] && ok "an unverified client (no CA) is refused by curl" || ko "server certificate accepted without the CA"
chk "default admin:admin is refused" "$(printf 'user = "admin:admin"\n' | curl -s -K - -o /dev/null -w '%{http_code}' --cacert "$CA" "$URL/")" 401
chk "client-certificate login (CN=monitor) works" "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" --cert "$S/os_monitor_cert" --key "$S/os_monitor_key" "$URL/_cluster/health")" 200
chk "app_rw login works with a password made of & ' \\ \$ \" and a space" "$(req app_rw GET /_cluster/health)" 403
chk "config.yml: anonymous auth is off (cluster health without credentials)" "$(curl -s -o /dev/null -w '%{http_code}' --cacert "$CA" "$URL/_cluster/health")" 401
req app_rw GET "/_plugins/_security/authinfo" >/dev/null; grep -q '"user_name":"app_rw"' "$TMP/out" && ok "app_rw authenticates as app_rw" || ko "app_rw did not authenticate"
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
sleep 6; curl -s "http://127.0.0.1:$EPORT/metrics" >"$TMP/metrics.txt"
chk "exporter reports elasticsearch_clusterinfo_up 1" "$(grep -c '^elasticsearch_clusterinfo_up{.*} 1$' "$TMP/metrics.txt")" 1
while read -r m _; do case $m in ''|'#'*) continue;; esac; grep -q "^${m}[{ ]" "$TMP/metrics.txt" && ok "metric $m present" || ko "metric $m ABSENT from the scrape"; done < "$U/observability/required-metrics.txt"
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
printf '%s\n' '{"description":"drop scratch","destructive":true,"guard":{"max_docs":2},"ops":[{"method":"DELETE","path":"/app-scratch-1"}]}' >"$W/migrations/0009_drop_scratch.json"
mig --dir "$W/migrations" >/dev/null 2>&1; chk "DELETE without --destructive is refused (exit 5)" "$?" 5
mig --dir "$W/migrations" --destructive >/dev/null 2>&1; chk "DELETE above the document-count guard is refused (exit 5)" "$?" 5
chk "the guarded index is still there" "$(req migrator GET /app-scratch-1/_count)" 200
printf '%s\n' '{"description":"drop scratch","destructive":true,"guard":{"max_docs":10},"ops":[{"method":"DELETE","path":"/app-scratch-1"}]}' >"$W/migrations/0009_drop_scratch.json"
mig --dir "$W/migrations" --destructive >/dev/null 2>&1; chk "DELETE within the guard succeeds" "$?" 0
chk "the index is gone" "$(req migrator GET /app-scratch-1/_count)" 404
printf '%s\n' '{"description":"half","ops":[{"method":"PUT","path":"/_component_template/half-ok","body":{"template":{"settings":{"index":{"number_of_shards":1}}}}},{"method":"PUT","path":"/_component_template/half-bad","body":{"template":{"mappings":{"properties":{"x":{"type":"nonsense"}}}}}}]}' >"$W/migrations/0010_half_failed.json"
mig --dir "$W/migrations" >"$TMP/half.out" 2>&1; chk "a migration failing halfway exits 1" "$?" 1
chk "its first op stays applied (nothing is transactional)" "$(req migrator GET /_component_template/half-ok)" 200
chk "its second op did not land" "$(req migrator GET /_component_template/half-bad)" 404
mig --dir "$W/migrations" >/dev/null 2>&1; chk "the next run refuses the DIRTY file (exit 6)" "$?" 6
req migrator POST /os_migrations/_refresh >/dev/null; req migrator GET /os_migrations/_doc/0010 >/dev/null; grep -Eq "\"status\": ?\"started\"" "$TMP/out" && ok "ledger shows 0010 as started" || { ko "ledger lost the dirty state"; head -c 300 "$TMP/out"; echo; }
sed -i.bak 's/orders settings/ORDERS/; s/"description": "component template: settings and analysis for orders"/"description": "edited"/' "$W/migrations/0001_orders_settings_component.json"; rm -f "$W/migrations/"*.bak
rm -f "$W/migrations/0010_half_failed.json"; mig --dir "$W/migrations" >/dev/null 2>&1; chk "an edited applied file is refused (checksum drift, exit 4)" "$?" 4
mig --unlock >/dev/null 2>&1; chk "--unlock is idempotent" "$?" 0
echo "live: $PASS PASS, $FAILN FAIL"
[ "$FAILN" -eq 0 ] && { echo "FAIL 0"; exit 0; } || exit 1
