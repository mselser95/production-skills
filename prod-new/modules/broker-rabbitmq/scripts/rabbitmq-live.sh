#!/usr/bin/env bash
# rabbitmq-live.sh - the live lane of the broker-rabbitmq module: proves on a REAL broker (the pinned
# image, via the module's own compose.yml) what the hermetic gate can only read in files.
#
#   bash scripts/rabbitmq-live.sh [part]      (the broker and the client image are both pinned by digest in rabbitmq/image.lock)
#
# part (each boots its own broker, runs well under 110 s, and removes it):
#   auth      TLS enforced, bad credentials refused, app user cannot administer, effective settings,
#             definitions imported with no guest user, the metrics endpoints serve every required name
#   delivery  publisher confirms (+ mandatory return), poison message -> DLQ after the delivery limit,
#             a confirmed message survives a SIGKILL of the broker (quorum queue)
#   alarm     a memory alarm blocks a publisher; it is confirmed after the alarm clears
#   drills    reject-publish nacks at max-length, poison + main queue keeps flowing, prefetch bounds in-flight, a dead
#             consumer's messages are redelivered and the idempotent handler dedups by message id, authorisation
#             (app: no declare/delete/bind, no other vhost; monitor: no publish, no consume)
#   mutants   MANUAL lane (not in `all`): breaks the declared policy and the queue arguments on a live broker and requires
#             the live policy assertion to go RED; every mutant has a green control before it and after its restore
#   mutants-drills  the same for the overflow and poison (delivery limit) drills
#   mutants-prefetch  the same for the prefetch drill (no basic.qos)
#   mutants-consumers  the same for the dedup drill (a handler that cannot dedup)
#   mutants-authz   the same for the app (configure granted) and monitor (write granted) permission drills
#   all       auth, delivery, alarm, drills in sequence (several minutes in total: run it from CI or by hand, not under 110 s)
# Containers and the project are named pskl-rabbitmq-live-<pid>; nothing else is touched.
# Passwords live in files in a private temp dir and reach the client as file paths, never as env or argv.
# NOT proven here: see README "What is NOT proven".
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
mod=$here/rabbitmq
part=${1:-all}
lock() { sed -n "s/^$1[[:space:]]*=[[:space:]]*//p" "$mod/image.lock" | head -n1; }
img="$(lock cli.image):$(lock cli.tag)@$(lock cli.digest)"
case "$img" in *:*@sha256:????????????????????????????????????????????????????????????????) ;; *) echo "rabbitmq-live: the client image in image.lock is not pinned by digest: $img" >&2; exit 2;; esac
case "$part" in auth|delivery|alarm|drills|mutants|mutants-drills|mutants-prefetch|mutants-consumers|mutants-authz|all) ;; *) echo "rabbitmq-live: unknown part '$part'" >&2; exit 2;; esac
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

cl() { timeout 100 docker run --rm --cpus 2 --pids-limit 128 --user "$(id -u):$(id -g)" -e HOME=/tmp --network "container:$name" \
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
  local st
  for _ in $(seq 1 40); do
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

# policy_ok: the effective policy and arguments of orders.work, read from the running broker; prints what is lacking, returns 1 on drift
policy_ok() {
  local eff want miss=0
  eff=$(rc list_queues -p app name arguments effective_policy_definition 2>&1 | grep -F 'orders.work' | tr -d '\r')
  echo "      effective: $eff"
  for want in '{"x-queue-type","quorum"}' '{<<"dead-letter-exchange">>, orders.dlx}' '{<<"dead-letter-strategy">>, at-least-once}' '{<<"delivery-limit">>, 5}' '{<<"overflow">>, reject-publish}'; do
    case "$eff" in *"$want"*) ;; *) echo "      effective policy lacks $want"; miss=$((miss+1));; esac
  done
  case "$eff" in *x-delivery-limit*|*x-dead-letter*|*x-overflow*) echo "      the queue itself carries policy-like arguments"; miss=$((miss+1));; esac
  [ "$miss" -eq 0 ]
}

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
  policy_ok && ok "effective orders.work: quorum, delivery-limit 5, DLX orders.dlx, at-least-once, reject-publish, no queue-level overrides" || bad "effective policy of orders.work drifted"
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
  local bg=$! seen=""
  for _ in $(seq 1 30); do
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

# ---- drills -------------------------------------------------------------------------------------------------------
# purge: a previous drill's consumer may still hold unacked messages until the broker notices its closed socket: wait (bounded) for
# zero unacked, then purge the ready ones
purge() {
  local un
  for _ in $(seq 1 10); do
    un=$(rc list_queues -p app name messages_unacknowledged 2>/dev/null | awk '$1=="orders.work" {print $2}')
    [ "${un:-0}" = 0 ] && break
    sleep 1
  done
  rc purge_queue -p app orders.work >/dev/null 2>&1
}
qval() { rc list_queues -p app name "$1" 2>/dev/null | awk '$1=="orders.work" {print $2}'; }
# each d_* runs one drill and returns its exit status; the probe's lines go to stdout
d_nack() {
  local out n len
  purge
  # shellcheck disable=SC2046
  out=$(cl nack $(cred app) --defs /k/definitions.json --extra 5 2>&1) || { printf '%s\n' "$out"; return 1; }
  printf '%s\n' "$out"
  n=$(printf '%s\n' "$out" | sed -n 's/^DECLARED-MAX-LENGTH //p' | head -n1)
  len=$(qval messages)
  echo "queue length after the drill: $len (declared max-length $n)"
  [ -n "$n" ] && [ "${len:-0}" -le "$n" ]
}
# shellcheck disable=SC2046
d_poison() { purge; cl poison $(cred app) --tag "${1:-live}"; }
PF=3
d_prefetch() {
  purge
  # shellcheck disable=SC2046
  cl prefetch $(cred app) --prefetch "$PF" --total 20
}
DEDUP=""
# shellcheck disable=SC2046,SC2086
d_crash() { purge; cl crash $(cred app) --tag crash $DEDUP; }
d_authz() {
  local r=0
  rc add_vhost other >/dev/null 2>&1 || { echo "could not create the second vhost"; return 1; }
  # shellcheck disable=SC2046
  cl authz $(cred app) --other-vhost / --other-vhost other || r=1
  rc delete_vhost other >/dev/null 2>&1
  return "$r"
}
# shellcheck disable=SC2046
d_monitor() { cl monitor $(cred monitor); }

part_drills() {
  boot || return
  drill "overflow: publishes beyond max-length are NACKED (reject-publish) and the client surfaces it" d_nack
  drill "poison message -> orders.dead after the delivery limit, and the main queue keeps flowing" d_poison drill-d
  local out
  # shellcheck disable=SC2046
  out=$(cl drain $(cred admin) --queue orders.dead 2>&1)
  case "$out" in *"MSG poison-drill-d first-death-reason=delivery_limit first-death-queue=orders.work"*) ok "dead-lettered message carries x-first-death-reason=delivery_limit, x-first-death-queue=orders.work";; *) printf '%s\n' "$out" | sed 's/^/      /'; bad "no death header on the dead-lettered message";; esac
  drill "prefetch: in-flight (unacked) deliveries never exceed the prefetch, read from the broker too" d_prefetch
  drill "consumer dies with unacked messages: requeued, redelivered=true, the idempotent handler dedups by message id" d_crash
  drill "authorisation: app cannot declare/delete exchanges or queues, bind, or open another vhost" d_authz
  drill "authorisation: monitor cannot publish or consume" d_monitor
}

# ---- live mutants (MANUAL lane) ----------------------------------------------------------------------------------
restore_defs() { rc import_definitions /run/secrets/definitions.json; }
# shellcheck disable=SC2046
# inv: the queue and exchange names of vhost app. A failed or empty read FAILS the call (two failed reads would otherwise compare equal).
inv() {
  local q e
  q=$(rc list_queues -p app name 2>/dev/null) || return 1
  e=$(rc list_exchanges -p app name 2>/dev/null) || return 1
  [ -n "$q" ] && [ -n "$e" ] || return 1
  printf '%s\n%s\n' "$q" "$e" | sort
}
# shellcheck disable=SC2046
restore_scrub() { cl scrub $(cred admin) && restore_defs; }
# shellcheck disable=SC2046
restore_queue() { cl reshape $(cred admin) --mode delete && restore_defs; }
set_pol() { rc set_policy -p app orders-work '^orders\.work$' "$1" --priority 10 --apply-to queues; }
pol_json() { printf '{"delivery-limit":%s,"max-length":10000,"max-length-bytes":104857600,"overflow":"%s","dead-letter-exchange":"%s","dead-letter-routing-key":"orders.dead","dead-letter-strategy":"%s"}' "$1" "$2" "$3" "$4"; }
r_pf() { PF=3; }
r_dedup() { DEDUP=""; }
setvar() { printf -v "$1" '%s' "$2"; }
# expect_red <label> <assertion fn> <restore fn> <mutation command...>: control green, mutate, assertion RED, restore, control green again
expect_red() {
  local label=$1 assertion=$2 restore=$3; shift 3
  if ! "$assertion" >"$tmp/m.log" 2>&1; then sed 's/^/      /' "$tmp/m.log" | tail -n 8; bad "$label: the unmutated control is not green"; return; fi
  ok "$label: unmutated control green"
  local before after; before=$(inv) || { bad "$label: could not read the broker's queues and exchanges before the mutation"; return; }
  "$@" >"$tmp/a.log" 2>&1 || { tail -n 3 "$tmp/a.log"; bad "$label: the mutation did not apply"; "$restore" >/dev/null 2>&1; return; }
  if "$assertion" >"$tmp/m.log" 2>&1; then sed 's/^/      /' "$tmp/m.log" | tail -n 6; bad "$label: the assertion stayed GREEN under the mutation"
  else ok "$label: assertion RED ($(grep -Em1 'FAIL|lacks|carries' "$tmp/m.log" | cut -c1-110))"; fi
  "$restore" >"$tmp/r.log" 2>&1 || { tail -n 3 "$tmp/r.log"; bad "$label: restore failed"; return; }
  after=$(inv) || { bad "$label: could not read the broker's queues and exchanges after the restore"; return; }
  [ "$after" = "$before" ] && ok "$label: the broker's queues and exchanges equal the pre-mutant list after the restore" || { diff <(printf '%s\n' "$before") <(printf '%s\n' "$after") | sed 's/^/      /'; bad "$label: the restore left a different queue/exchange list"; }
  "$assertion" >"$tmp/m.log" 2>&1 && ok "$label: control green after the restore" || { sed 's/^/      /' "$tmp/m.log" | tail -n 6; bad "$label: not green after the restore"; }
}
part_mutants() {
  boot || return
  # the declared policy and queue arguments (assertion: policy_ok, item 1)
  expect_red "policy delivery-limit 6"        policy_ok restore_defs set_pol "$(pol_json 6 reject-publish orders.dlx at-least-once)"
  expect_red "policy overflow drop-head"      policy_ok restore_defs set_pol "$(pol_json 5 drop-head orders.dlx at-least-once)"
  expect_red "policy at-most-once"            policy_ok restore_defs set_pol "$(pol_json 5 reject-publish orders.dlx at-most-once)"
  expect_red "policy dead-letter exchange"    policy_ok restore_defs set_pol "$(pol_json 5 reject-publish orders.other at-least-once)"
  expect_red "policy removed"                 policy_ok restore_defs rc clear_policy -p app orders-work
  # shellcheck disable=SC2046
  expect_red "queue re-declared classic"      policy_ok restore_queue cl reshape $(cred admin) --mode classic
  # shellcheck disable=SC2046
  expect_red "queue carries x-delivery-limit" policy_ok restore_queue cl reshape $(cred admin) --mode limit-arg
}
part_mutants_drills() {
  boot || return
  # the drills: each is broken on the broker (or in the client setting) and must go RED
  expect_red "nack drill under overflow drop-head"        d_nack     restore_defs set_pol "$(pol_json 5 drop-head orders.dlx at-least-once)"
  expect_red "poison drill under delivery-limit 3"        d_poison   restore_defs set_pol "$(pol_json 3 reject-publish orders.dlx at-least-once)"
}
part_mutants_prefetch() {
  boot || return
  expect_red "prefetch drill with no basic.qos"           d_prefetch r_pf setvar PF 0
}
part_mutants_consumers() {
  boot || return
  expect_red "crash drill with a handler that cannot dedup" d_crash  r_dedup setvar DEDUP --no-dedup
}
part_mutants_authz() {
  boot || return
  expect_red "authz drill: app granted configure"         d_authz    restore_scrub rc set_permissions -p app app '.*' '^orders\.ex$' '^orders\.work$'
  expect_red "monitor drill: monitor granted write"       d_monitor  restore_scrub rc set_permissions -p app monitor '^$' '^orders\.ex$' '^$'
}

t_all=$SECONDS
case "$part" in
  auth) part_auth;;
  delivery) part_delivery;;
  alarm) part_alarm;;
  drills) part_drills;;
  mutants) part_mutants;;
  mutants-drills) part_mutants_drills;;
  mutants-prefetch) part_mutants_prefetch;;
  mutants-consumers) part_mutants_consumers;;
  mutants-authz) part_mutants_authz;;
  all) part_auth; down; part_delivery; down; part_alarm; down; part_drills;;
esac
echo "rabbitmq-live: $part: FAIL $fails ($((SECONDS-t_all))s)"
[ "$fails" -eq 0 ]
