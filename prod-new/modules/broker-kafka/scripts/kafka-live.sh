#!/usr/bin/env bash
# kafka-live.sh - the LIVE test: a real broker (the pinned apache/kafka image, one combined KRaft node, SASL_SSL + SCRAM,
# ACLs default-deny), driven only by the image's own kafka-*.sh tools. NOT part of the hermetic selftest (needs docker,
# ~2-3 minutes on one CPU). Run from the module root (or a scratch copy of it):  bash scripts/kafka-live.sh
#   1. start the stack (+ jmx agent + kafka_exporter), 2. apply topics.yaml twice (idempotent), drift = 0,
#   3. an out-of-band retention change is DRIFT, apply heals it, 4. SCRAM users + the ACLs derived from the spec,
#   5. an unauthorised user and a wrong password are refused, the authorised producer succeeds,
#   6. an idempotent acks=all producer (a producer id exists on the partition; idempotence with acks=1 is refused),
#   7. a consumer group reads, 8. both exporters expose every name in required-metrics.txt (lag value checked),
#   Runs in its own compose project (pskafka-live-<pid>); `down -v` only ever hits that project; KAFKA_LIVE_KEEP=1 keeps only it.
#   9. buf breaking turns RED on a removed field (control green). Tears the stack down unless KAFKA_LIVE_KEEP=1.
set -uo pipefail
root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"; k="$root/kafka"; cd "$k" || exit 2
P="pskafka-live-$$"; export KAFKA_PROJECT="$P"; C="$P-kafka"   # its OWN project: never touches a running dev stack
# (fixed host ports 9092/9404/9308: if a dev stack holds them this run fails to start, it does not wipe anything)
lockref() { awk -F' *= *' -v k="$1" '$1==k".image"{i=$2} $1==k".tag"{t=$2} $1==k".digest"{d=$2} END{print i":"t"@"d}' image.lock; }
fails=0; ok() { echo "PASS $*"; }; bad() { echo "FAIL $*"; fails=$((fails + 1)); }
t0=$SECONDS
tool() { docker exec -i "$C" sh -c "KAFKA_OPTS= KAFKA_HEAP_OPTS='-Xmx192m -XX:TieredStopAtLevel=1' /opt/kafka/bin/$*"; }
BS="--bootstrap-server kafka:9092"; ADM="--command-config /etc/kafka/conf/client-admin.properties"
cleanup() { [[ ${KAFKA_LIVE_KEEP:-0} == 1 ]] || bash "$root/scripts/kafka-up.sh" down >/dev/null 2>&1; [[ -n ${buftmp:-} ]] && rm -rf -- "$buftmp"; }
trap cleanup EXIT

KAFKA_UID="$(id -u)"; KAFKA_GID="$(id -g)"; export KAFKA_UID KAFKA_GID   # init.sh output is 0600: the broker runs as the SAME uid
docker run --rm --cpus 2 --user "$KAFKA_UID:$KAFKA_GID" -v "$k":/k -w /k --entrypoint sh "$(lockref kafka)" /k/bootstrap/init.sh >/dev/null 2>&1 || { bad "init.sh"; exit 1; }
bash "$root/scripts/kafka-up.sh" up >/tmp/kafka-live-up.log 2>&1 && ok "stack up and healthy ($((SECONDS - t0))s)" || { bad "stack did not become healthy"; docker logs "$C" 2>&1 | tail -5; exit 1; }
echo "broker uid: $(docker exec "$C" id -u) (expected $KAFKA_UID)"
[[ "$(docker exec "$C" id -u)" == "$KAFKA_UID" ]] && ok "broker runs as the uid that owns the 0600 secrets" || bad "broker uid differs from the init.sh uid"
modes="$(stat -c %a secrets/kafka_admin_password secrets/kafka_tls_password secrets/kafka_exporter_password tls/ca.key tls/server.key tls/keystore.p12 tls/truststore.p12 2>/dev/null || stat -f %Lp secrets/kafka_admin_password secrets/kafka_tls_password secrets/kafka_exporter_password tls/ca.key tls/server.key tls/keystore.p12 tls/truststore.p12)"
[[ "$(sort -u <<<"$modes")" == 600 ]] && ok "secrets, CA/server keys and keystores are mode 600 on the host" || bad "loose file modes: $modes"
# Docker Desktop bind mounts hide uid checks, so prove the mechanism on a tmpfs: a 0600 file is readable by its uid and refused to another
docker rm -f "$P-permprobe" >/dev/null 2>&1
docker run -d --rm --name "$P-permprobe" --cpus 0.5 --memory 128m --user 1000:1000 --tmpfs /t --entrypoint sleep "$(lockref kafka)" 60 >/dev/null
docker exec -u root "$P-permprobe" sh -c 'echo s > /t/f; chown 4242:4242 /t/f; chmod 600 /t/f'
docker exec -u 4242 "$P-permprobe" cat /t/f >/dev/null 2>&1 && ok "same uid reads its 0600 file" || bad "same uid cannot read"
docker exec -u 4243 "$P-permprobe" cat /t/f >/dev/null 2>&1 && bad "another uid read a 0600 file" || ok "another uid is refused (0600)"
docker rm -f "$P-permprobe" >/dev/null 2>&1

# 2/3 topics as code
bash bootstrap/apply.sh apply dev && bash bootstrap/apply.sh apply dev && ok "apply twice (idempotent)" || bad "apply"
bash bootstrap/apply.sh drift dev >/dev/null && ok "drift = 0 after apply" || bad "drift after apply"
tool "kafka-configs.sh $BS $ADM --alter --entity-type topics --entity-name orders.created.v1 --add-config retention.ms=1000" >/dev/null 2>&1
dout="$(bash bootstrap/apply.sh drift dev 2>&1)"
if grep -q 'DRIFT: orders.created.v1 retention.ms' <<<"$dout"; then ok "out-of-band retention.ms change is reported as drift"; else bad "drift not detected"; fi
bash bootstrap/apply.sh apply dev && bash bootstrap/apply.sh drift dev >/dev/null && ok "apply heals the drift" || bad "heal"

# 4. users: svc-orders (producer), svc-billing (consumer), svc-intruder (valid user, no ACL)
# per-user passwords in PW_<user, - -> _> (bash 3.2 has no associative arrays)
pwget() { local v="PW_${1//-/_}"; printf '%s' "${!v}"; }
for u in svc-orders svc-billing svc-intruder; do
  printf -v "PW_${u//-/_}" '%s' "$(head -c 30 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 24)"
  # The password travels on stdin into a 0600 file on the container's tmpfs and kafka-configs reads it with --add-config-file: it is on no argv (host or container).
  # Value form in a file is `SCRAM-SHA-512=password=<pw>` (the brackets of --add-config are stripped by its parser; a file value is not parsed that way).
  # Docs: https://kafka.apache.org/documentation/#security_sasl_scram_credentials  (UNPROVEN in the image: a live run must show the user authenticates, see section 4 below)
  docker exec -i "$C" sh -c "umask 077; cat > /tmp/add-$u.properties" >/dev/null 2>&1 <<EOP || bad "write credential file $u"
SCRAM-SHA-512=password=$(pwget "$u")
EOP
  tool "kafka-configs.sh $BS $ADM --alter --entity-type users --entity-name $u --add-config-file /tmp/add-$u.properties" >/dev/null 2>&1 || bad "create user $u"
  docker exec "$C" rm -f "/tmp/add-$u.properties" >/dev/null 2>&1
done
mkprops() { # mkprops <name> <user> <password> : client file inside the container's tmpfs
  docker exec -i "$C" sh -c "umask 077; cat > /tmp/$1.properties" <<EOP
security.protocol=SASL_SSL
sasl.mechanism=SCRAM-SHA-512
sasl.jaas.config=org.apache.kafka.common.security.scram.ScramLoginModule required username="$2" password="$3";
ssl.truststore.type=PKCS12
ssl.truststore.location=/etc/kafka/tls/truststore.p12
ssl.truststore.password=$(cat secrets/kafka_tls_password)
EOP
}
for u in svc-orders svc-billing svc-intruder; do mkprops "$u" "$u" "$(pwget "$u")"; done
mkprops svc-orders-wrongpw svc-orders "not-the-password"
produce() { # produce <props> <extra producer args...> ; stdin = records
  local p="$1"; shift
  tool "kafka-console-producer.sh $BS --producer.config /tmp/$p.properties --topic orders.created.v1 --producer-property max.block.ms=8000 --producer-property request.timeout.ms=6000 --producer-property delivery.timeout.ms=9000 $*" 2>&1
}

# 5. authorisation and authentication
out="$(printf 'x\n' | produce svc-intruder)"
grep -qE 'TopicAuthorizationException|Not authorized' <<<"$out" && ok "unauthorised user svc-intruder is refused (no ACL)" || { bad "intruder was not refused"; echo "${out:0:300}"; }
out="$(printf 'x\n' | produce svc-orders-wrongpw)"
grep -qE 'Authentication failed|SaslAuthenticationException' <<<"$out" && ok "wrong password is refused (authentication)" || { bad "wrong password not refused"; echo "${out:0:300}"; }

# CONTROL for both refusals: the SAME produce by the SAME intruder succeeds once the ACL is granted, and is refused again once removed
tool "kafka-acls.sh $BS $ADM --add --allow-principal User:svc-intruder --operation Write --operation Describe --topic orders.created.v1" >/dev/null 2>&1
out="$(printf 'c1\n' | produce svc-intruder)"
grep -qiE 'exception|error|not authorized' <<<"$out" && bad "control: intruder still refused WITH the ACL" || ok "control: the same user is accepted once the ACL exists (the refusal was the ACL)"
tool "kafka-acls.sh $BS $ADM --remove --force --allow-principal User:svc-intruder --operation Write --operation Describe --topic orders.created.v1" >/dev/null 2>&1
out="$(printf 'x\n' | produce svc-intruder)"
grep -qE 'TopicAuthorizationException|Not authorized' <<<"$out" && ok "refused again after the ACL is removed" || bad "ACL removal did not restore the refusal"
# EFFECTIVE broker config, not the file: what the running broker reports
eff="$(tool "kafka-configs.sh $BS $ADM --describe --entity-type brokers --entity-name 1 --all" 2>&1)"
for kv in auto.create.topics.enable=false unclean.leader.election.enable=false; do
  grep -qE "^[[:space:]]*${kv//./\\.}[[:space:]]" <<<"$eff" && ok "effective broker config: $kv" || bad "effective broker config lacks $kv"
done

# A regular service user (svc-billing, a valid consumer) cannot ADMINISTER: no topic creation, no ACL changes; the admin control succeeds
BC="--command-config /tmp/svc-billing.properties"
out="$(tool "kafka-topics.sh $BS $BC --create --topic probe.tmp.v1 --partitions 1 --replication-factor 1" 2>&1)"
grep -qiE 'not authorized|authorization' <<<"$out" && ok "svc-billing cannot create a topic (refused)" || { bad "svc-billing topic create was not refused"; echo "${out:0:200}"; }
out="$(tool "kafka-acls.sh $BS $BC --add --allow-principal User:svc-billing --operation All --topic orders.created.v1" 2>&1)"
grep -qiE 'not authorized|authorization' <<<"$out" && ok "svc-billing cannot add ACLs (refused)" || { bad "svc-billing ACL add was not refused"; echo "${out:0:200}"; }
out="$(tool "kafka-topics.sh $BS $ADM --create --topic probe.tmp.v1 --partitions 1 --replication-factor 1" 2>&1)"
grep -q 'Created topic' <<<"$out" && ok "control: admin creates the same topic" || bad "control: admin create failed: ${out:0:200}"
tool "kafka-topics.sh $BS $ADM --delete --topic probe.tmp.v1" >/dev/null 2>&1

# 6. idempotent producer, acks=all
out="$(printf 'o1\no2\no3\n' | produce svc-orders --producer-property acks=all --producer-property enable.idempotence=true)"
if grep -qiE 'exception|error|not authorized' <<<"$out"; then bad "authorised idempotent producer failed"; echo "${out:0:400}"; else ok "svc-orders produced 3 records (acks=all, enable.idempotence=true)"; fi
pid=0
for p in 0 1 2; do
  n="$(tool "kafka-transactions.sh $BS $ADM describe-producers --topic orders.created.v1 --partition $p" 2>/dev/null | grep -cE '^[0-9]+[[:space:]]')"; pid=$((pid + n))
done
((pid >= 1)) && ok "broker holds $pid producer id(s) for the topic: the producer was idempotent" || bad "no producer id on any partition"
out="$(printf 'x\n' | produce svc-orders --producer-property acks=1 --producer-property enable.idempotence=true)"
grep -q 'acks' <<<"$out" && ok "idempotence with acks=1 is rejected by the client" || { bad "acks=1 + idempotence was accepted"; echo "${out:0:200}"; }

# 7. consumer group reads 2 of 3 and commits
out="$(tool "kafka-console-consumer.sh $BS --consumer.config /tmp/svc-billing.properties --topic orders.created.v1 --group svc-billing --from-beginning --max-messages 2 --timeout-ms 25000" 2>&1)"
n="$(grep -cE '^[co][0-9]$' <<<"$out")"; ((n == 2)) && ok "svc-billing consumed 2 records" || { bad "consumer got $n records"; echo "${out:0:300}"; }

# 8. both exporters, required metrics, real names
jmx="$(curl -s --max-time 20 http://127.0.0.1:9404/metrics)"; exp="$(curl -s --max-time 20 http://127.0.0.1:9308/metrics)"
miss=0
while read -r src name; do
  [[ -z ${src:-} || $src == \#* ]] && continue
  body="$jmx"; [[ $src == exporter ]] && body="$exp"
  grep -qE "^$name(\{| )" <<<"$body" || { bad "metric $name missing from $src"; miss=1; }
done <observability/required-metrics.txt
((miss == 0)) && ok "every name in required-metrics.txt is exposed (jmx $(grep -c '^kafka_' <<<"$jmx") series, exporter $(grep -c '^kafka_' <<<"$exp") series)"
lag="$(awk '/^kafka_consumergroup_lag\{/ && /consumergroup="svc-billing"/ && /topic="orders.created.v1"/ {s+=$NF} END{print s+0}' <<<"$exp")"
[[ $lag == 2 ]] && ok "kafka_consumergroup_lag{svc-billing, orders.created.v1} sums to 2 (4 produced, 2 consumed)" || bad "consumer lag is $lag, expected 2"
apc="$(awk '/^kafka_controller_active_controller_count/ {print $NF}' <<<"$jmx")"; [[ $apc == 1.0 ]] && ok "ActiveControllerCount = 1" || bad "ActiveControllerCount = $apc"

# 9. buf breaking: removing a field is RED, the untouched copy is green
buftmp="$(mktemp -d "${TMPDIR:-/tmp}/kafka-buf.XXXXXX")"; cp -R schemas "$buftmp/old"; cp -R schemas "$buftmp/new"
buf() { docker run --rm --init --cpus 1 --memory 512m --user "$(id -u):$(id -g)" -e HOME=/tmp --tmpfs /tmp -v "$buftmp":/w -w /w "$(lockref buf)" "$@" 2>&1; }
buf breaking new --against old >/dev/null && ok "buf breaking: unchanged schema is green" || bad "buf breaking control"
grep -v 'currency = 4' "$buftmp/old/orders/v1/order_created.proto" >"$buftmp/new/orders/v1/order_created.proto"
bout="$(buf breaking new --against old)"; brc=$?; ((brc != 0)) && grep -q currency <<<"$bout" && ok "buf breaking: removing a field is RED (nonzero exit, names the field)" || bad "buf breaking did not catch the removal"

echo "kafka-live: $fails failed, $((SECONDS - t0))s"
((fails == 0))
