#!/usr/bin/env bash
# pulsar-live.sh - the LIVE test: a real broker (the pinned apachepulsar/pulsar image, `standalone`, token auth +
# authorization on, no auto-creation), driven by the image's own pulsar-admin / REST / Java client. NOT part of the hermetic
# selftest (needs docker, ~2 minutes on 2 CPUs). Run from anywhere:  bash scripts/pulsar-live.sh
#   1 start (own project, loopback ports picked at run time) 2 secrets generated at run time, app tokens are not superusers
#   3 the admin step twice (idempotent, FAIL 0) 4 every namespace policy read back equals the spec
#   5 no token / bad token / app token on the admin API are refused, /metrics/ needs a token
#   6 produce, consume, ack, reconsumeLater -> retry topic, nack -> redelivery -> dead-letter topic (DlqProbe.java)
#   7 an app role is refused outside its grants, no topic auto-creation 8 /metrics/ carries every name in required-metrics.txt
#   9 out-of-band policy drift is healed by re-applying the spec.
# Works on a scratch COPY of the module (the checkout stays clean). Cleans up by container/network id only: no `prune`,
# nothing removed by name. PULSAR_LIVE_KEEP=1 keeps the stack and prints its container id.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work=$(mktemp -d "${TMPDIR:-/tmp}/pspulsar-live.XXXXXX")
cid=""; nid=""
cleanup() {
  if [ -n "${PULSAR_LIVE_KEEP:-}" ]; then echo "kept: container $cid, files $work"; return; fi
  # by id only; remove, then PROVE it is gone (a removal that raced the stop is retried once)
  if [ -n "$cid" ]; then
    docker rm -f -v "$cid" >/dev/null 2>&1
    docker inspect "$cid" >/dev/null 2>&1 && { sleep 3; docker rm -f -v "$cid" >/dev/null 2>&1; }
    docker inspect "$cid" >/dev/null 2>&1 && echo "WARN container $cid still exists: remove it with docker rm -f -v $cid"
  fi
  [ -n "$nid" ] && docker network rm "$nid" >/dev/null 2>&1
  rm -rf "$work"
}
trap cleanup EXIT
cp -R "$root/pulsar" "$root/scripts" "$work/"; k="$work/pulsar"
P="pspulsar-live-$$"; export PULSAR_PROJECT="$P" PULSAR_UID; PULSAR_UID=$(id -u)
export PULSAR_HTTP_PORT=$((20000 + RANDOM % 10000)) PULSAR_BROKER_PORT=$((30000 + RANDOM % 10000))
fails=0; ok() { echo "PASS $*"; }; bad() { echo "FAIL $*"; fails=$((fails + 1)); }
t0=$SECONDS
dx() { docker exec -e HOME=/tmp "$cid" "$@"; }
# rest <role-token-file inside container> <method> <path>: prints "<http code> <body>"
rest() { dx sh -c '{ [ -z "$0" ] || printf "header = \"Authorization: Bearer %s\"\n" "$(cat "$0")"; } | curl -s -w " %{http_code}" -K - -X "$1" "http://localhost:8080$2"' "$1" "$2" "$3"; }
admin_get() { rest /run/secrets/pulsar_admin_token GET "$1"; }
spec="$k/namespaces/namespaces.json"

# 1 start -----------------------------------------------------------------------------------------------------------
cd "$k" || exit 2
bash bootstrap/init.sh >/dev/null 2>"$work/init.err" && ok "init: signing key and tokens generated at run time" || { bad "init"; tail -n 5 "$work/init.err"; exit 1; }
if docker compose up -d --wait >"$work/up.log" 2>&1; then ok "broker healthy (authenticated health call)"; else tail -n 8 "$work/up.log"; bad "broker did not become healthy"; cid=$(docker compose ps -q pulsar 2>/dev/null); exit 1; fi
cid=$(docker compose ps -q pulsar)
nid=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.NetworkID}} {{end}}' "$cid" | awk '{print $1}')
[ -n "$cid" ] || { bad "no container id"; exit 1; }

# 2 token subjects -----------------------------------------------------------------------------------------------
supers=$(sed -n 's/^superUserRoles=//p' conf/standalone.conf)
for role in $(python3 -I ../scripts/pulsar_plan.py app-roles namespaces/namespaces.json); do
  sub=$(python3 -I -c 'import base64,json,sys; t=open(sys.argv[1]).read().strip().split(".")[1]; print(json.loads(base64.urlsafe_b64decode(t+"="*(-len(t)%4)))["sub"])' "secrets/pulsar_app_${role}_token")
  case ",$supers," in *",$sub,"*) bad "app token $role has a superuser subject";; *) [ "$sub" = "$role" ] && ok "app token $role: subject is the role, not a superuser" || bad "app token $role: subject $sub";; esac
done

# 3 admin step twice -----------------------------------------------------------------------------------------------
PULSAR_CONTAINER=$cid bash bootstrap/apply.sh >"$work/apply1.log" 2>&1; [[ "$(tail -n 1 "$work/apply1.log")" == *'FAIL 0' ]] && ok "admin step 1: every command applied" || { tail -n 6 "$work/apply1.log"; bad "admin step 1"; }
PULSAR_CONTAINER=$cid bash bootstrap/apply.sh >"$work/apply2.log" 2>&1; [[ "$(tail -n 1 "$work/apply2.log")" == *'FAIL 0' ]] && ok "admin step 2: idempotent (FAIL 0 again)" || { tail -n 6 "$work/apply2.log"; bad "admin step 2 (idempotency)"; }

# 4 policies read back == spec -----------------------------------------------------------------------------------
want() { python3 -I ../scripts/pulsar_plan.py expect namespaces/namespaces.json "$1" "$2"; }
# jf <json> <key | key/subkey>: one value out of the parsed document (data is parsed, never evaluated)
jf() { python3 -I -c 'import json,sys; d=json.loads(sys.argv[1]); print(d[sys.argv[2]] if sys.argv[2] in d else d[sys.argv[2].split("/")[0]][sys.argv[2].split("/")[1]])' "$1" "$2"; }
for ns in $(python3 -I -c 'import json,sys; [print(n["name"]) for n in json.load(open(sys.argv[1]))["namespaces"]]' "$spec"); do
  r=$(admin_get "/admin/v2/namespaces/$ns/retention"); r=${r% *}
  [ "$(jf "$r" retentionSizeInMB)/$(jf "$r" retentionTimeInMinutes)" = "$(want "$ns" retention_mb)/$(want "$ns" retention_min)" ] && ok "$ns retention == spec" || bad "$ns retention: $r"
  q=$(admin_get "/admin/v2/namespaces/$ns/backlogQuotaMap"); q=${q% *}
  got="$(jf "$q" destination_storage/limit)/$(jf "$q" destination_storage/policy)/$(jf "$q" message_age/limitTime)/$(jf "$q" message_age/policy)"
  [ "$got" = "$(want "$ns" quota_bytes)/$(want "$ns" quota_policy)/$(want "$ns" quota_age)/$(want "$ns" quota_policy)" ] && ok "$ns backlog quota (size and age) == spec" || bad "$ns backlog quota: $q"
  t=$(admin_get "/admin/v2/namespaces/$ns/messageTTL"); [ "${t% *}" = "$(want "$ns" ttl)" ] && ok "$ns message TTL == spec (${t% *} s)" || bad "$ns message TTL: $t"
  v=$(admin_get "/admin/v2/namespaces/$ns/deduplication"); [ "${v% *}" = "$(want "$ns" dedup)" ] && ok "$ns deduplication == spec" || bad "$ns deduplication: $v"
  v=$(admin_get "/admin/v2/namespaces/$ns/schemaValidationEnforced"); [ "$v" = "true 200" ] && ok "$ns schema validation enforced" || bad "$ns schema validation: $v"
  v=$(admin_get "/admin/v2/namespaces/$ns/isAllowAutoUpdateSchema"); [ "$v" = "false 200" ] && ok "$ns clients cannot auto-update a schema" || bad "$ns auto-update schema: $v"
  v=$(admin_get "/admin/v2/namespaces/$ns/autoTopicCreation"); case $v in *'"allowAutoTopicCreation":false'*) ok "$ns topic auto-creation off";; *) bad "$ns auto-creation: $v";; esac
  pm=$(admin_get "/admin/v2/namespaces/$ns/permissions"); pm=${pm% *}
  [ "$(python3 -I -c 'import json,sys; print(json.dumps({k: sorted(v) for k, v in sorted(json.loads(sys.argv[1]).items())}, sort_keys=True))' "$pm")" = "$(want "$ns" perms)" ] && ok "$ns grants == spec (app roles only, no superuser listed)" || bad "$ns grants: $pm"
done
v=$(admin_get "/admin/v2/schemas/shop/orders/events/schema"); case $v in *'"type":"STRING"'*) ok "schema registry holds the uploaded STRING schema";; *) bad "schema: $v";; esac

# 5 refusals -------------------------------------------------------------------------------------------------------
dx sh -c 'umask 077; printf "%s" not-a-token > /tmp/bad.tok'
for case_ in "no token|" "garbage token|/tmp/bad.tok"; do
  name=${case_%%|*}; tf=${case_#*|}
  a=$(rest "$tf" GET /admin/v2/tenants); m=$(rest "$tf" GET /metrics/)
  [ "${a##* }" = 401 ] && [ "${m##* }" = 401 ] && ok "$name: admin API and /metrics/ answer 401" || bad "$name: admin ${a##* }, metrics ${m##* }"
done
docker exec -i "$cid" sh -c 'umask 077; cat > /tmp/orders.tok' < secrets/pulsar_app_orders-app_token
docker exec -i "$cid" sh -c 'umask 077; cat > /tmp/audit.tok' < secrets/pulsar_app_audit-reader_token
a=$(rest /tmp/orders.tok POST /admin/v2/namespaces/shop/orders/retention); c1=${a##* }
a2=$(rest /tmp/orders.tok PUT /admin/v2/namespaces/shop/evil); c2=${a2##* }
case "$c1:$c2" in 40[13]:40[13]) ok "app token cannot change a namespace policy ($c1) nor create a namespace ($c2)";; *) bad "app token on the admin API: $c1 $c2";; esac

# 6, 7 the consumer-side proof ------------------------------------------------------------------------------------
docker exec -i "$cid" sh -c 'cat > /tmp/DlqProbe.java' < probe/DlqProbe.java
probe() { # probe <mode> <token>: PROBE lines to the log, rc of the probe
  dx java -Xmx256m -cp '/pulsar/lib/*' /tmp/DlqProbe.java "$1" pulsar://localhost:6650 "/tmp/$2.tok" 2>&1 | grep '^PROBE' >"$work/probe-$1.log"; return "${PIPESTATUS[0]}"; }
for m in "flow orders 5" "deny-orders orders 3" "deny-audit audit 3"; do
  set -- $m
  probe "$1" "$2"; rc=$?
  n=$(grep -c ' ok' "$work/probe-$1.log")
  if [ "$rc" -eq 0 ] && [ "$n" -eq "$3" ]; then ok "probe $1: $n/$3 checks"; sed 's/^/     /' "$work/probe-$1.log"; else bad "probe $1: rc=$rc, $n/$3"; sed 's/^/     /' "$work/probe-$1.log"; fi
done

# 8 metrics ------------------------------------------------------------------------------------------------------
dx sh -c 'printf "header = \"Authorization: Bearer %s\"\n" "$(cat /run/secrets/pulsar_broker_token)" | curl -s -K - http://localhost:8080/metrics/ > /tmp/metrics.txt'
miss=0
while IFS= read -r name; do
  case $name in ''|'#'*) continue;; esac
  dx grep -q "^$name{" /tmp/metrics.txt || { bad "metric $name missing from /metrics/"; miss=1; }
done < observability/required-metrics.txt
[ $miss -eq 0 ] && ok "/metrics/ carries every name in required-metrics.txt"
dx grep -q '^pulsar_storage_size{.*events-dlq' /tmp/metrics.txt && ok "the dead-letter topic is visible in storage metrics" || bad "dead-letter topic not in /metrics/"

# 9 drift heals ---------------------------------------------------------------------------------------------------
dx bin/pulsar-admin namespaces set-message-ttl --messageTTL 1 shop/orders >/dev/null 2>&1
t=$(admin_get /admin/v2/namespaces/shop/orders/messageTTL); [ "${t% *}" = 1 ] && ok "drift injected out of band (TTL 1)" || bad "drift not injected: $t"
PULSAR_CONTAINER=$cid bash bootstrap/apply.sh >"$work/apply3.log" 2>&1
t=$(admin_get /admin/v2/namespaces/shop/orders/messageTTL); [ "${t% *}" = "$(want shop/orders ttl)" ] && ok "the admin step healed the drift" || bad "drift not healed: $t"

echo "pulsar-live: FAIL $fails ($((SECONDS - t0))s)"
[ "$fails" -eq 0 ]
