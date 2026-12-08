#!/usr/bin/env bash
# rabbitmq-live.sh - the live lane of the broker-rabbitmq module: proves on a REAL broker (the pinned
# image, via the module's own compose.yml) what the hermetic gate can only read in files.
#
#   RABBITMQ_LIVE_CLIENT_IMAGE=<image with python3 >= 3.9> bash scripts/rabbitmq-live.sh [part]
#
# part (each boots its own broker, runs well under 110 s, and removes it):
#   auth      TLS enforced, bad credentials refused, app user cannot administer, effective settings,
#             definitions imported with no guest user, the metrics endpoints serve every required name
#   delivery  publisher confirms (+ mandatory return), poison message -> DLQ after the delivery limit,
#             a confirmed message survives a SIGKILL of the broker (quorum queue)
#   alarm     a memory alarm blocks a publisher; it is confirmed after the alarm clears
#   all       the three, in sequence (about 2.5 minutes in total: run it from CI or by hand, not under 110 s)
# Containers and the project are named pskl-rabbitmq-live-<pid>; nothing else is touched.
# Passwords live in files in a private temp dir and reach the client as file paths, never as env or argv.
# NOT proven here: see README "What is NOT proven".
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
mod=$here/rabbitmq
part=${1:-all}
img=${RABBITMQ_LIVE_CLIENT_IMAGE:-}
[ -n "$img" ] || { echo "rabbitmq-live: set RABBITMQ_LIVE_CLIENT_IMAGE to an image with python3 (the client pin is a second-pass item)" >&2; exit 2; }
case "$part" in auth|delivery|alarm|all) ;; *) echo "rabbitmq-live: unknown part '$part'" >&2; exit 2;; esac
command -v docker >/dev/null || { echo "rabbitmq-live: docker not found" >&2; exit 2; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pskl-rabbitmq-live.XXXXXX")
export COMPOSE_PROJECT_NAME="pskl-rabbitmq-live-$$"
export RABBITMQ_SECRETS_DIR="$tmp/secrets"
export RABBITMQ_AMQPS_HOST_PORT=0
export RABBITMQ_MGMT_HOST_PORT=0
[ "$(uname -s)" = Linux ] && { RABBITMQ_UID=$(id -u); RABBITMQ_GID=$(id -g); export RABBITMQ_UID RABBITMQ_GID; }
name="${COMPOSE_PROJECT_NAME}-rabbitmq-1"
fails=0
ok() { echo "OK    $1"; }
bad() { echo "FAIL  $1"; fails=$((fails+1)); }
down() { ( cd "$mod" && timeout 60 docker compose down -v >/dev/null 2>&1 ); }
trap 'down; rm -rf "$tmp"' EXIT

lock() { sed -n "s/^$1[[:space:]]*=[[:space:]]*//p" "$mod/image.lock" | head -n1; }
cl() { timeout 100 docker run --rm --cpus 1 --pids-limit 128 --user "$(id -u):$(id -g)" -e HOME=/tmp --network "container:$name" \
  -v "$here/scripts:/s:ro" -v "$tmp/secrets:/k:ro" "$img" python3 -I /s/amqp_probe.py "$@" --cafile /k/ca.pem; }
rc() { timeout 60 docker exec "$name" rabbitmqctl -q "$@"; }
# drill <label> <command...>: run a probe scenario, echo its lines, count a non-zero exit as FAIL.
drill() {
  local label=$1 t0=$SECONDS out rc_=0; shift
  out=$("$@" 2>&1) || rc_=$?
  printf '%s\n' "$out" | sed 's/^/      /'
  [ "$rc_" -eq 0 ] && ok "$label ($((SECONDS-t0))s)" || bad "$label (rc=$rc_)"
}
wait_healthy() {
  local i st
  for i in $(seq 1 40); do
    st=$(docker inspect -f '{{.State.Health.Status}}' "$name" 2>/dev/null || true)
    [ "$st" = healthy ] && return 0
    sleep 2
  done
  return 1
}
boot() {
  local t0=$SECONDS
  [ -e "$tmp/secrets/definitions.json" ] || bash "$mod/bootstrap/gen-secrets.sh" "$tmp/secrets" >/dev/null 2>&1 || { bad "gen-secrets"; return 1; }
  ( cd "$mod" && timeout 100 docker compose up -d >"$tmp/up.log" 2>&1 ) || { tail -n 5 "$tmp/up.log"; bad "compose up"; return 1; }
  wait_healthy && ok "broker healthy ($((SECONDS-t0))s)" || { bad "broker not healthy within 80s"; docker logs "$name" 2>&1 | tail -n 5; return 1; }
}
cred() { printf '%s' "--user $1 --password-file /k/$1_password"; }

part_auth() {
  boot || return
  # shellcheck disable=SC2046
  drill "plaintext AMQP refused" cl plain-refused $(cred app)
  # shellcheck disable=SC2046
  drill "bad credentials refused (guest, wrong password)" cl bad-auth $(cred app)
  # shellcheck disable=SC2046
  drill "least privilege: app cannot declare/write DLX/read DLQ/administer; management roles" cl acl $(cred app) \
    --admin-user admin --admin-password-file /k/admin_password --monitor-user monitor --monitor-password-file /k/monitor_password
  local users vh
  users=$(rc list_users | awk 'NR>1 {print $1}' | sort | tr '\n' ' ')
  [ "$users" = "admin app monitor " ] && ok "definitions imported: users are exactly admin app monitor (no guest)" || bad "users: $users"
  vh=$(rc list_vhosts | awk 'NR>1 {print $1}' | sort | tr '\n' ' ')
  [ "$vh" = "app " ] && ok "only vhost app exists (no default /)" || bad "vhosts: $vh"
  local pol
  pol=$(rc list_policies -p app | grep -c 'delivery-limit')
  [ "$pol" -eq 1 ] && ok "delivery-limit policy loaded" || bad "delivery-limit policy missing"
  local ct
  ct=$(rc eval 'application:get_env(rabbit, consumer_timeout).' | tr -d '\r')
  [ "$ct" = "{ok,600000}" ] && ok "consumer_timeout effective: $ct" || bad "consumer_timeout effective: $ct"
  docker exec "$name" wget -qO- http://127.0.0.1:15692/metrics > "$tmp/m1.txt" 2>/dev/null || bad "scrape /metrics"
  docker exec "$name" wget -qO- 'http://127.0.0.1:15692/metrics/detailed?family=queue_coarse_metrics' > "$tmp/m2.txt" 2>/dev/null || bad "scrape /metrics/detailed"
  cat "$tmp/m1.txt" "$tmp/m2.txt" | grep -v '^#' | sed 's/[{ ].*//' | sort -u > "$tmp/names.txt"
  local m miss=0
  while IFS= read -r m; do
    case "$m" in ''|'#'*) continue;; esac
    grep -Fxq -- "$m" "$tmp/names.txt" || { echo "      missing metric: $m"; miss=$((miss+1)); }
  done < "$mod/observability/required-metrics.txt"
  [ "$miss" -eq 0 ] && ok "every name in required-metrics.txt is served by the endpoints" || bad "$miss required metric(s) missing from the scrape"
  grep -Fq 'rabbitmq_resident_memory_limit_bytes 805306368' "$tmp/m1.txt" && ok "effective memory limit = 768MiB (805306368)" || bad "memory limit metric differs from conf"
  grep -Fq 'rabbitmq_disk_space_available_limit_bytes 1000000000' "$tmp/m1.txt" && ok "effective disk_free_limit = 1GB (1000000000)" || bad "disk limit metric differs from conf"
  local pub
  pub=$(docker ps --filter "name=^${name}\$" --format '{{.Ports}}')
  case "$pub" in *15692*) bad "port 15692 is published: $pub";; *) ok "metrics port 15692 is not published ($pub)";; esac
}

part_delivery() {
  boot || return
  # the EFFECTIVE policy and arguments of orders.work, read from the running broker: a definitions file that drifted is caught here
  local eff
  eff=$(rc list_queues -p app name arguments effective_policy_definition 2>&1 | grep -F 'orders.work' | tr -d '\r')
  echo "      effective: $eff"
  local want miss=0
  for want in '{"x-queue-type","quorum"}' '{<<"dead-letter-exchange">>, orders.dlx}' '{<<"dead-letter-strategy">>, at-least-once}' '{<<"delivery-limit">>, 5}' '{<<"overflow">>, reject-publish}'; do
    case "$eff" in *"$want"*) ;; *) echo "      effective policy lacks $want"; miss=$((miss+1));; esac
  done
  case "$eff" in *x-delivery-limit*|*x-dead-letter*|*x-overflow*) echo "      the queue itself carries policy-like arguments"; miss=$((miss+1));; esac
  [ "$miss" -eq 0 ] && ok "effective orders.work: quorum, delivery-limit 5, DLX orders.dlx, at-least-once, reject-publish, no queue-level overrides" || bad "effective policy of orders.work drifted ($miss)"
  # shellcheck disable=SC2046
  drill "publisher confirms: 3 messages confirmed; mandatory publish to an unbound key is returned" cl publish $(cred app) --count 3 --tag survive
  docker kill "$name" >/dev/null 2>&1; docker start "$name" >/dev/null 2>&1
  wait_healthy && ok "broker back after SIGKILL" || { bad "broker not healthy after SIGKILL"; return; }
  local out
  # shellcheck disable=SC2046
  out=$(cl drain $(cred admin) --queue orders.work 2>&1)
  printf '%s\n' "$out" | sed 's/^/      /'
  case "$out" in *"MSG survive-0"*"MSG survive-1"*"MSG survive-2"*"COUNT 3"*) ok "3 confirmed messages survived SIGKILL on the quorum queue (NOT a power-loss proof)";; *) bad "messages lost across SIGKILL";; esac
  # shellcheck disable=SC2046
  drill "poison message: stops after delivery-limit + 1 deliveries" cl poison $(cred app) --tag live
  # shellcheck disable=SC2046
  out=$(cl drain $(cred admin) --queue orders.dead 2>&1)
  case "$out" in *"MSG poison-live first-death-reason=delivery_limit first-death-queue=orders.work"*) ok "poison message is in orders.dead with x-first-death-reason=delivery_limit";; *) printf '%s\n' "$out" | sed 's/^/      /'; bad "poison message not in orders.dead";; esac
}

part_alarm() {
  boot || return
  rc set_vm_memory_high_watermark absolute 1MiB >/dev/null || { bad "could not raise the memory alarm"; return; }
  # shellcheck disable=SC2046
  cl blocked $(cred app) --tag live > "$tmp/blocked.log" 2>&1 &
  local bg=$! i seen=""
  for i in $(seq 1 30); do
    grep -Fq 'MARK UNCONFIRMED-WHILE-ALARM' "$tmp/blocked.log" && { seen=1; break; }
    sleep 1
  done
  [ -n "$seen" ] && ok "publish unconfirmed while the memory alarm is set (publisher blocked)" || bad "no blocked publisher within 30s"
  rc set_vm_memory_high_watermark absolute 768MiB >/dev/null || bad "could not clear the memory alarm"
  local brc=0
  wait "$bg" || brc=$?
  sed 's/^/      /' "$tmp/blocked.log"
  [ "$brc" -eq 0 ] && ok "publisher confirmed after the alarm cleared" || bad "blocked drill rc=$brc"
  grep -Fq "notifications=['blocked']" "$tmp/blocked.log" && ok "connection.blocked notification received" || bad "no connection.blocked notification"
}

t_all=$SECONDS
case "$part" in
  auth) part_auth;;
  delivery) part_delivery;;
  alarm) part_alarm;;
  all) part_auth; down; part_delivery; down; part_alarm;;
esac
echo "rabbitmq-live: $part: FAIL $fails ($((SECONDS-t_all))s)"
[ "$fails" -eq 0 ]
