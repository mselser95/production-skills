#!/usr/bin/env bash
# nats-live.sh - the module against a REAL server, in containers (NOT in the hermetic selftest).
# Starts the server + exporter with compose, applies streams/consumers as code, then proves:
#   1. an anonymous connection and a wrong password are refused, monitoring is not reachable
#   2. apply-streams.sh is idempotent
#   3. two publishes with the same Nats-Msg-Id store ONE message (dedup)
#   4. nacking until max_deliver lands the MAX_DELIVERIES advisory in the DLQ stream
#   5. the exporter scrape contains every name in observability/required-metrics.txt
# Containers are named pskl-nats-live-*; only those are removed. Exit 0 = all proven.
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/nats
lock() { sed -n "s/^$1[[:space:]]*=[[:space:]]*//p" "$here/image.lock" | head -n1; }
cli_img="$(lock cli.image):$(lock cli.tag)@$(lock cli.digest)"
srv_img="$(lock server.image):$(lock server.tag)@$(lock server.digest)"
proj=pskl-nats-live
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pskl-nats-live.XXXXXX")
fails=0
cleanup() {
  ( cd "$here" && NATS_SECRETS_DIR=$tmp/secrets COMPOSE_PROJECT_NAME=$proj \
      docker compose -p $proj -f compose.yml -f compose.observability.yml down -v --remove-orphans >/dev/null 2>&1 )
  rm -rf "$tmp"
}
trap cleanup EXIT
ok() { echo "OK    $1"; }
bad() { echo "FAIL  $1"; fails=$((fails+1)); }
# Credentials reach natscli through a CONTEXT FILE (0600, in a private directory, bind-mounted read-only), never through -e / an
# exported variable: an environment or an argv shows in `ps`, /proc/<pid>/environ and `docker inspect`.
# mkctx <context name> <nats user> <file holding the password>
mkctx() { local d="$tmp/ctx/$1/nats/context"; ( umask 077; mkdir -p "$d"; printf '{"url":"nats://nats:4222","user":"%s","password":"%s"}\n' "$2" "$(cat "$3")" > "$d/$1.json" ); }
nrun() { local c=$1; shift; docker run --rm --network ${proj}_default --cpus 1 --memory 256m --pids-limit 100 --user "$(id -u):$(id -g)" \
    -v "$tmp/cfg:/nats:ro" -v "$tmp/ctx/$c:/ctx:ro" -e XDG_CONFIG_HOME=/ctx -e NATS_CONTEXT="$c" "$cli_img" "$@"; }
cli() { nrun app "$@"; }    # authenticated as APP
adm() { nrun admin "$@"; }  # authenticated as ADMIN (stream administration, observation)
anon() { docker run --rm --network ${proj}_default --cpus 1 --memory 256m --pids-limit 100 --user "$(id -u):$(id -g)" \
    -e NATS_URL=nats://nats:4222 "$cli_img" "$@"; }

# Config applied = the shipped files, except the redelivery delays are shortened to 1s so the
# test takes seconds (the policy and every other field are the shipped ones).
mkdir -p "$tmp/cfg"
cp -R "$here/bootstrap" "$here/streams" "$here/consumers" "$tmp/cfg/"
sed -e 's/"ack_wait": 5000000000/"ack_wait": 1000000000/' -e 's/"backoff": \[5000000000, 30000000000\]/"backoff": [1000000000, 1000000000]/' \
  "$here/consumers/ORDERS.orders-worker.json" > "$tmp/cfg/consumers/ORDERS.orders-worker.json"
cmp -s "$tmp/cfg/consumers/ORDERS.orders-worker.json" "$here/consumers/ORDERS.orders-worker.json" && { echo "FAIL  test-copy sed changed nothing"; exit 1; }
bash "$here/bootstrap/gen-auth.sh" "$tmp/secrets" >/dev/null || { echo "FAIL  gen-auth"; exit 1; }
mkctx app app "$tmp/secrets/app_password"; mkctx admin admin "$tmp/secrets/admin_password"
cd "$here" || exit 1
NATS_UID=$(id -u); NATS_GID=$(id -g)
export NATS_SECRETS_DIR=$tmp/secrets NATS_HOST_PORT=0 COMPOSE_PROJECT_NAME=$proj NATS_UID NATS_GID
timeout 240 docker compose -p $proj -f compose.yml -f compose.observability.yml up -d --wait >"$tmp/up.log" 2>&1 \
  || { tail -n 20 "$tmp/up.log"; echo "FAIL  compose up"; exit 1; }
ok "server healthy (compose --wait, /healthz via busybox wget)"
uid=$(docker exec ${proj}-nats-1 id -u 2>/dev/null || true)
[ "$uid" = "$NATS_UID" ] && [ "$uid" != 0 ] && ok "server runs as the secrets owner's uid $uid (non-root)" || bad "server uid is '$uid', expected $NATS_UID"
# secrets are owner-only on the host ...
modes=$(python3 -I -c 'import os,stat,sys;print(" ".join(oct(stat.S_IMODE(os.stat(p).st_mode)) for p in sys.argv[1:]))' "$tmp/secrets" "$tmp/secrets/auth.conf" "$tmp/secrets/app_password" "$tmp/secrets/admin_password" "$tmp/secrets/sys_password")
[ "$modes" = "0o700 0o600 0o600 0o600 0o600" ] && ok "secrets modes: dir 0700, auth.conf and password files 0600" || bad "secrets modes: $modes"
# ... and the kernel enforces it. A named volume (Docker Desktop hides ownership on bind mounts):
# a 0600 file owned by uid 12345 is readable as 12345 and refused to 54321.
pv=${proj}-perm
docker volume create $pv >/dev/null
docker run --rm -i --user 0:0 --cap-drop ALL --cap-add CHOWN --cap-add DAC_OVERRIDE --cap-add FOWNER --entrypoint sh -v $pv:/v "$srv_img" \
  -c 'cat > /v/auth.conf && chown 12345:12345 /v/auth.conf && chmod 600 /v/auth.conf && chown 12345:12345 /v && chmod 700 /v' < "$tmp/secrets/auth.conf"
docker run --rm --cpus 2 --user 12345:12345 --cap-drop ALL --entrypoint sh -v $pv:/v:ro "$srv_img" -c 'cat /v/auth.conf >/dev/null' >/dev/null 2>&1 \
  && ok "0600 secret is readable by its owner uid" || bad "owner uid cannot read its 0600 secret"
docker run --rm --cpus 2 --user 54321:54321 --cap-drop ALL --entrypoint sh -v $pv:/v:ro "$srv_img" -c 'cat /v/auth.conf >/dev/null' >/dev/null 2>&1 \
  && bad "a different uid READ the 0600 secret" || ok "a different uid is refused the 0600 secret"
docker volume rm $pv >/dev/null

# users: the tree's users (strict parser, rendered config) == the secrets rendered == the users the
# server accepts (each authenticates with its own password)
treeusers=$(python3 -I "$here/../scripts/nats-gen-conf.py" users "$here/.." 2>&1) || { echo "$treeusers"; bad "auth.json fails the generator's validation"; }
# the rendered auth.conf must be the generator's render (hashes aside); a stale one is refused
gen="$here/../scripts/nats-gen-conf.py"
python3 -I "$gen" fresh "$here/.." "$tmp/secrets/auth.conf" >/dev/null && ok "rendered auth.conf is fresh (== render of auth.json, hashes aside)" || bad "rendered auth.conf is not fresh"
sed 's/"_INBOX\.>"/">"/' "$tmp/secrets/auth.conf" > "$tmp/stale.conf"
python3 -I "$gen" fresh "$here/.." "$tmp/stale.conf" >/dev/null 2>&1 && bad "a stale/hand-edited auth.conf was accepted by the freshness check" || ok "stale auth.conf refused by the freshness check"
tu=$(echo "$treeusers" | sed -n 's/^[A-Z]*://p' | sort | tr '\n' ' '); pf=$(ls "$tmp/secrets" | sed -n 's/_password$//p' | sort | tr '\n' ' ')
[ "$tu" = "$pf" ] && ok "users in the rendered config equal the password files ($tu)" || bad "tree users '$tu' != password files '$pf'"
for u in $tu; do
  mkctx "u-$u" "$u" "$tmp/secrets/${u}_password"
  nrun "u-$u" nats rtt >/dev/null 2>&1 \
    && ok "server accepts user $u with its own password" || bad "server refused user $u"
done
# effective server values (not the config text): fsync policy and monitor bind
jsz=$(docker exec ${proj}-nats-1 wget -q -O- 'http://127.0.0.1:8222/jsz?config=1' 2>&1)
grep -Eq '"sync_always": ?true' <<<"$jsz" && ok "effective config: JetStream sync_always=true (/jsz?config=1)" || bad "sync_always not true: $(echo "$jsz" | grep -o 'sync[a-z_]*": *[^,]*' | head -n2 | tr '\n' ' ')"
varz=$(docker exec ${proj}-nats-1 wget -q -O- http://127.0.0.1:8222/varz 2>&1)
grep -Eq '"http_host": ?"127\.0\.0\.1"' <<<"$varz" && ok "effective config: monitor bound to 127.0.0.1 (/varz http_host)" || bad "monitor host: $(echo "$varz" | grep -o 'http_host[^,]*')"

# 1. refusals
out=$(anon nats pub orders.created x 2>&1); rc=$?
[ $rc -ne 0 ] && grep -qi 'authorization violation' <<<"$out" && ok "anonymous connection refused" || bad "anonymous accepted (rc=$rc): $out"
printf wrong > "$tmp/wrongpw"; mkctx wrong app "$tmp/wrongpw"
out=$(nrun wrong nats pub orders.created x 2>&1); rc=$?
[ $rc -ne 0 ] && ok "wrong password refused" || bad "wrong password accepted"
out=$(cli wget -q -T 3 -O /dev/null http://nats:8222/healthz 2>&1); rc=$?
[ $rc -ne 0 ] && ok "monitoring port 8222 unreachable off-loopback" || bad "monitoring reachable from the network"

# 2. streams + consumers as code, idempotent
adm sh /nats/bootstrap/apply-streams.sh >"$tmp/apply1.log" 2>&1 || { cat "$tmp/apply1.log"; bad "apply-streams first run"; }
adm sh /nats/bootstrap/apply-streams.sh >"$tmp/apply2.log" 2>&1 && ok "apply-streams twice (idempotent): $(tr '\n' ';' < "$tmp/apply1.log")" || { cat "$tmp/apply2.log"; bad "apply-streams second run"; }

# 3. dedup
cli nats pub orders.created -H Nats-Msg-Id:order-1 '{"id":1}' >/dev/null 2>&1
cli nats pub orders.created -H Nats-Msg-Id:order-1 '{"id":1}' >/dev/null 2>&1
n=$(adm nats stream info ORDERS -j | jq -r '.state.messages')
[ "$n" = "1" ] && ok "dedup: 2 publishes with one Nats-Msg-Id store $n message" || bad "dedup: stored $n messages"

# 4. poison message -> max_deliver -> advisory -> DLQ. Deterministic: every attempt is one
# blocking fetch+NAK, and the loop ends on SERVER state (a message in the DLQ stream), bounded
# at 20 attempts; no fixed sleeps. Assertions are on server truth, not on client-side counts
# (a NAK lost under load makes the server redeliver on its own).
bodies=0; d=0; tries=0
for i in $(seq 1 20); do
  tries=$i
  cli nats consumer next ORDERS orders-worker --nak --count 1 >"$tmp/next.$i" 2>&1 && grep -Fq '{"id":1}' "$tmp/next.$i" && bodies=$((bodies+1))
  d=$(adm nats stream info DLQ -j 2>/dev/null | jq -r '.state.messages' 2>/dev/null)
  [[ $d =~ ^[1-9][0-9]*$ ]] && break   # a failed read (empty/garbled) keeps the loop going
done
echo "      fetch attempts: $tries, deliveries with the body seen by the client: $bodies"
[ "$bodies" -ge 1 ] && ok "pull consumer as app received the message BODY ({\"id\":1})" || bad "message body never received: $(head -c 200 "$tmp/next.1")"
[ "$d" -ge 1 ] 2>/dev/null && ok "MAX_DELIVERIES advisory captured in DLQ ($d)" || bad "DLQ empty after $tries attempts"
adv=$(adm nats stream get DLQ 1 2>&1)
grep -q 'io.nats.jetstream.advisory.v1.max_deliver' <<<"$adv" && grep -Eq '"deliveries": ?3' <<<"$adv" \
  && ok "DLQ message is the max_deliver advisory with deliveries=3 (server truth)" || bad "advisory: $(echo "$adv" | head -c 300)"
ci=$(adm nats consumer info ORDERS orders-worker -j | jq -r '"\(.config.max_deliver) \(.config.ack_policy)"')
[ "$ci" = "3 explicit" ] && ok "consumer on the server: max_deliver 3, explicit ack" || bad "consumer config: $ci"

# 4b. least privilege: the service user cannot administer or forge
out=$(cli nats stream rm ORDERS -f 2>&1); rc=$?
st=$(adm nats stream info ORDERS -j 2>/dev/null | jq -r '.config.name')
[ "$st" = ORDERS ] && { [ $rc -ne 0 ] && ok "app cannot delete a stream (stream rm refused, ORDERS still exists)" || bad "stream rm exited 0"; } || bad "app DELETED the ORDERS stream"
cli nats consumer rm ORDERS orders-worker -f >/dev/null 2>&1; rc=$?
adm nats consumer info ORDERS orders-worker >/dev/null 2>&1 && [ $rc -ne 0 ] && ok "app cannot delete a consumer (refused, consumer still exists)" || bad "app consumer rm (rc=$rc) or consumer gone"
cli nats consumer add ORDERS rogue --pull --defaults >/dev/null 2>&1; rc=$?
adm nats consumer info ORDERS rogue >/dev/null 2>&1 && bad "app CREATED a consumer" || { [ $rc -ne 0 ] && ok "app cannot create a consumer (refused, none created)" || bad "consumer add rc=0"; }
out=$(cli nats pub unrelated.subject x 2>&1); rc=$?
{ [ $rc -ne 0 ] || grep -qi 'permissions violation' <<<"$out"; } && ok "app publish to an unrelated subject refused" || bad "unrelated publish accepted: $out"
out=$(cli nats pub '$JS.EVENT.ADVISORY.CONSUMER.MAX_DELIVERIES.ORDERS.forged' '{"forged":true}' 2>&1); rc=$?
d2=$(adm nats stream info DLQ -j | jq -r '.state.messages')
{ [ $rc -ne 0 ] || grep -qi 'permissions violation' <<<"$out"; } && [ "$d2" = "$d" ] && ok "app cannot forge a DLQ advisory (refused, DLQ still $d2)" || bad "forged advisory: DLQ $d -> $d2, $out"

# 5. scrape
cli curl -s http://nats:7777/metrics >"$tmp/metrics.txt" 2>/dev/null
[ -s "$tmp/metrics.txt" ] || bad "empty scrape"
if [ -n "${NATS_DUMP_METRICS:-}" ]; then cp "$tmp/metrics.txt" "$NATS_DUMP_METRICS"; fi
miss=0
while IFS= read -r m; do
  case $m in ''|'#'*) continue;; esac
  grep -q "^${m}[{ ]" "$tmp/metrics.txt" || { echo "      missing metric: $m"; miss=$((miss+1)); }
done < "$here/observability/required-metrics.txt"
[ $miss -eq 0 ] && ok "scrape contains every required metric" || bad "$miss required metrics missing from the scrape"

echo "nats-live: FAIL $fails"
[ $fails -eq 0 ]
