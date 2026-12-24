#!/usr/bin/env bash
# cache-streams-live.sh - LIVE proof of the work-queue overlay (redis/streams/) against the real
# pinned images (Docker needed; NOT hermetic, NOT part of the selftest). Starts the overlay's own
# compose files in a scratch copy with generated TEST secrets, then:
#   1. CONFIG GET equals streams/conf/expected-config.txt; non-root, read-only rootfs; plaintext refused
#   2. the adversarial cases (streams/client/live_cases.py): redelivery after min-idle, exactly one
#      dead letter, no double holding, the janitor never trims an unacked entry (and a blind MAXLEN
#      does), role denials with controls, dedup by idempotency key, safe deregistration, OOM backpressure
#   3. durability (mode --durability): kill -9 of the server between XADD and restart under `everysec` and under
#      `always`, and a control with AOF switched off that DOES lose the writes
#   4. exporter scrape contains every name in streams/observability/required-metrics.txt, no ACL denial
#   5. promtool check + test of the alert rules
# `--durability`: only section 3 (three restarts: its own run, to stay under 110 s).
# `--mutants`: the unmutated control, then each behaviour mutant of the reference client and one ACL
# mutant; each must turn its case RED, each asserted APPLIED. Exit 0 = all green.
# Env: STREAMS_LIVE_PROJECT (compose project and container prefix, default mcr-streams).
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
U="$ROOT/redis"
SD="$U/streams"
MODE="${1:-all}"
P="${STREAMS_LIVE_PROJECT:-mcr-streams}"
CT="$P-valkey-streams-1"
EX="$P-exporter-streams-1"
S="$(mktemp -d "${TMPDIR:-/tmp}/cache-streams-live.XXXXXX")"
fail=0; pass=0
ok()  { pass=$((pass+1)); echo "PASS  [${SECONDS}s] $*"; }
bad() { fail=$((fail+1)); echo "FAIL  $*"; }
lockv() { grep -E "^$2 *=" "$1" | head -1 | sed 's/^[^=]*= *//'; }
PROM="$(lockv "$U/observability/image.lock" prometheus.image):$(lockv "$U/observability/image.lock" prometheus.tag)@$(lockv "$U/observability/image.lock" prometheus.digest)"
VIMG="$(lockv "$U/image.lock" valkey.image):$(lockv "$U/image.lock" valkey.tag)@$(lockv "$U/image.lock" valkey.digest)"
DC() { (cd "$S/redis/streams" && docker compose -p "$P" -f compose.streams.yml -f compose.streams-observability.yml "$@"); }
cleanup() { DC down -v --remove-orphans >/dev/null 2>&1; rm -r "$S" 2>/dev/null; }
trap cleanup EXIT
export STREAMS_UID=1000 STREAMS_GID=1000   # the generating uid owns the 0600 secret files

cp -R "$U" "$S/redis"
docker run --rm --init --cpus 1 --memory 512m --user 1000 --entrypoint bash -v "$S/redis:/w" ps-ci:26.04 \
  -c 'cd /w && bash bootstrap/tls-init.sh && cd streams && bash bootstrap/gen-streams-acl.sh' >"$S/gen.txt" 2>&1 || { echo "FAIL  secret generation"; tail -n 3 "$S/gen.txt"; exit 1; }

vq() { local a; for a in "$@"; do printf '"%s" ' "$(printf '%s' "$a" | sed 's/[\\"]/\\&/g')"; done; printf '\n'; } # valkey-cli double-quoted tokens
authl() { printf 'AUTH %s %s\n' "$1" "$(cat "$2")"; } # the credential rides on the client's STDIN (printf is a builtin: no argv, no environment)
dropok() { awk 'NR==1 && $0=="OK" {next} {print; fflush()}'; }
vc() { # vc <user> <valkey-cli words...>  (AUTH on stdin)
  local u="$1"; shift
  { authl "$u" "$S/redis/secrets/streams_${u}_password"; vq "$@"; } |
    docker exec -i "$CT" valkey-cli --tls --cacert /run/secrets/tls_ca -h localhost 2>&1 | dropok
}
expect() { if printf '%s' "$3" | grep -qE "$2"; then ok "$1"; else bad "$1 (wanted /$2/, got: $(printf '%s' "$3" | head -c 120))"; fi; }
PY() { # PY <client dir on the host> <live_cases args...> : the reference client, inside the compose network, non-root
  docker run --rm --network "${P}_default" --cpus 1 --memory 256m --pids-limit 100 --user 1000 \
    -e QHOST=valkey -e QCA=/w/secrets/tls_ca -e QSECRETS=/w/secrets -v "$S/redis:/w:ro" -v "$1:/c:ro" \
    ps-ci:26.04 timeout 100 python3 -I -B /c/live_cases.py /c "${@:2}" 2>&1
}
up() { DC up -d --wait --wait-timeout 60 >/dev/null 2>&1; }

DC config -q && ok "compose config (streams + observability)" || bad "compose config"
DC up --no-start >/dev/null 2>&1
docker run --rm --user 0 --entrypoint chown -v "${P}_streamsdata:/data" "$VIMG" "$STREAMS_UID:$STREAMS_GID" /data >/dev/null 2>&1
up && ok "stack healthy (valkey-streams + exporter)" || { bad "stack did not become healthy"; DC logs --tail 15 2>&1 | tail -n 20; exit 1; }
CLIENT="$S/redis/streams/client"
FNLUA="$S/redis/streams/conf/functions/streamguards.lua"
loadfn() { vc admin FUNCTION LOAD REPLACE "$(cat "$1")" | tail -n 1; }   # an operator provisions the sweep function as admin (persisted in the AOF)
[ "$(loadfn "$FNLUA")" = streamguards ] && ok "sweep function library loaded as admin" || { bad "sweep function library did not load"; exit 1; }

if [ "$MODE" = --mutants ]; then
  MF="${2:-.}"   # optional name filter (ERE) so the mutants can run in two halves under the 110 s cap; the control runs the selected cases
  sel_cases="$(python3 -I -B "$CLIENT/mutants.py" list | while read -r mn mc; do echo "$mn" | grep -qE "$MF" && echo "$mc"; done | sort -u | tr '\n' ',' | sed 's/,$//')"
  echo acl | grep -qE "$MF" && sel_cases="${sel_cases:+$sel_cases,}acl"
  python3 -I -B "$CLIENT/mutants.py" fnlist | while read -r mn _; do echo "$mn" | grep -qE "$MF" && echo hit; done | grep -q hit && case ",$sel_cases," in *,sweep,*) ;; *) sel_cases="${sel_cases:+$sel_cases,}sweep";; esac
  [ -n "$sel_cases" ] || { echo "FAIL  mutant filter '$MF' matched nothing"; exit 1; }
  out="$(PY "$CLIENT" --only "$sel_cases")"; echo "$out" | grep '^FAIL' | head -n 5
  echo "$out" | tail -n 1 | grep -qE 'FAIL 0$' && ok "control: the unmutated client passes the selected cases ($sel_cases): $(echo "$out" | tail -n 1)" || { bad "control suite is not green: no mutant result means anything"; exit 1; }
  nm=0
  while read -r name cs; do
    echo "$name" | grep -qE "$MF" || continue
    nm=$((nm+1)); d="$S/mut/$name"; mkdir -p "$d"; cp "$CLIENT/live_cases.py" "$d/"
    if ! am="$(python3 -I -B "$CLIENT/mutants.py" apply "$name" "$CLIENT" "$d" 2>&1)"; then bad "mutant $name was NOT applied: $am"; continue; fi
    cmp -s "$CLIENT/streamq.py" "$d/streamq.py" && { bad "mutant $name: file identical to the original"; continue; }
    o="$(PY "$d" --only "$cs")"
    if printf '%s' "$o" | grep -q "^FAIL $cs:" && ! printf '%s' "$o" | tail -n 1 | grep -q 'FAIL 0$'; then ok "mutant $name -> RED in case $cs: $(printf '%s' "$o" | grep -m1 "^FAIL $cs:" | cut -c1-120)"
    else bad "mutant $name survived case $cs: $(printf '%s' "$o" | tail -n 1)"; fi
  done < <(python3 -I -B "$CLIENT/mutants.py" list)
  mkdir -p "$S/mut"
  # function mutants: the library is replaced by a mutated copy, the sweep case must go RED, the original is loaded back
  while read -r name cs; do
    echo "$name" | grep -qE "$MF" || continue
    nm=$((nm+1)); python3 -I -B "$CLIENT/mutants.py" fnapply "$name" "$FNLUA" "$S/mut/$name.lua" || { bad "function mutant $name was NOT applied"; continue; }
    cmp -s "$FNLUA" "$S/mut/$name.lua" && { bad "function mutant $name: file identical to the original"; continue; }
    [ "$(loadfn "$S/mut/$name.lua")" = streamguards ] || { bad "function mutant $name did not load"; continue; }
    o="$(PY "$CLIENT" --only "$cs")"
    if printf '%s' "$o" | grep -q "^FAIL $cs:" && ! printf '%s' "$o" | tail -n 1 | grep -q 'FAIL 0$'; then ok "function mutant $name -> RED in case $cs: $(printf '%s' "$o" | grep -m1 "^FAIL $cs:" | cut -c1-110)"
    else bad "function mutant $name survived case $cs: $(printf '%s' "$o" | tail -n 1)"; fi
    loadfn "$FNLUA" >/dev/null
  done < <(python3 -I -B "$CLIENT/mutants.py" fnlist)
  o="$(PY "$CLIENT" --only sweep)"; echo "$o" | tail -n 1 | grep -q 'FAIL 0$' && ok "after reloading the original function the sweep case is green again (control)" || bad "sweep case red after the original function was reloaded"
  # ACL mutant, at runtime: grant the producer XDEL, the denial case must go RED; ACL LOAD restores the file
  if echo acl | grep -qE "$MF"; then
  vc admin ACL SETUSER producer +xdel >/dev/null
  vc admin ACL GETUSER producer | grep -q xdel && ok "ACL mutant applied (producer +xdel shows in ACL GETUSER)" || bad "ACL mutant NOT applied"
  o="$(PY "$CLIENT" --only acl)"; nm=$((nm+1))
  printf '%s' "$o" | grep -q '^FAIL acl: producer denied: XDEL' && ok "ACL mutant (producer +xdel) -> RED: $(printf '%s' "$o" | grep -m1 '^FAIL acl' | cut -c1-100)" || bad "ACL mutant survived: $(printf '%s' "$o" | tail -n 1)"
  vc admin ACL LOAD >/dev/null
  o="$(PY "$CLIENT" --only acl)"; printf '%s' "$o" | tail -n 1 | grep -q 'FAIL 0$' && ok "after ACL LOAD the acl case is green again (control)" || bad "acl case still red after ACL LOAD"
  fi
  echo "cache-streams-live: mutants $nm PASS $pass FAIL $fail"
  [ "$fail" = 0 ]; exit $?
fi

if [ "$MODE" = --durability ]; then
# 3. durability: kill -9 between the acknowledged XADD and the restart
dura() { # dura <label> <stream>: seed 200, leave 10 pending, kill -9, restart, count
  local st="$2" npend
  PY "$CLIENT" seed "$st" 200 | tail -n 1 | grep -q 'seeded 200' || { bad "$1: seeding failed"; return; }
  vc admin XREADGROUP GROUP g c1 COUNT 10 STREAMS "$st" '>' >/dev/null
  docker kill -s KILL "$CT" >/dev/null 2>&1
  up || { bad "$1: server did not come back after kill -9"; return; }
  npend="$(vc admin XPENDING "$st" g | sed -n 1p)"; case "$npend" in *[!0-9]*|'') npend=0;; esac
  echo "$(vc admin XLEN "$st") $npend"
}
r="$(dura everysec q:dura-everysec)"
vc admin FUNCTION LIST | grep -qx streamguards && ok "the sweep function library survived kill -9 and the restart (persisted in the AOF)" || bad "the sweep function library is gone after the restart"
[ "$r" = "200 10" ] && ok "kill -9 under appendfsync everysec: 200 acknowledged XADDs and 10 pending records survived the restart" || bad "kill -9 under everysec: got '$r', wanted '200 10'"
expect "appendfsync is back to everysec after the restart (always was never persisted in the file)" '^everysec' "$(vc admin CONFIG GET appendfsync | sed -n 2p)"
vc admin CONFIG SET appendfsync always >/dev/null
r="$(dura always q:dura-always)"
[ "$r" = "200 10" ] && ok "kill -9 under appendfsync always: 200 XADDs and 10 pending records survived" || bad "kill -9 under always: got '$r', wanted '200 10'"
vc admin CONFIG SET appendonly no >/dev/null
r="$(dura none q:dura-noaof)"
[ "$r" = "0 0" ] && ok "control: with AOF switched off the same kill -9 LOSES all 200 writes (so the two survivals above are not vacuous)" || bad "control with appendonly no: got '$r', wanted '0 0'"
expect "after the restart the earlier streams are still there" '^200' "$(vc admin XLEN q:dura-everysec)"

else
# 1. effective configuration
n=0; while IFS= read -r line; do
  case "$line" in ''|'#'*) continue;; esac
  key="${line%% *}"; want="${line#* }"; [ "$want" = "$line" ] && want=""
  got="$(vc admin CONFIG GET "$key" | sed -n 2p)"
  n=$((n+1))
  [ "$got" = "$want" ] || bad "CONFIG GET $key = '$got', declared '$want'"
done < "$SD/conf/expected-config.txt"
ok "CONFIG GET compared with $n declared values (mismatches are listed as FAIL above)"
expect "ACL LIST shows default user off" '^user default off' "$(vc admin ACL LIST)"
[ "$(docker inspect -f '{{.Config.User}} {{.HostConfig.ReadonlyRootfs}}' "$CT")" = "$STREAMS_UID:$STREAMS_GID true" ] && ok "valkey-streams runs non-root, read-only rootfs" || bad "valkey-streams user/rootfs"
docker exec "$CT" valkey-cli -h localhost -p 6379 PING 2>&1 | grep -q PONG && bad "plaintext client got PONG: the port is not TLS only" || ok "plaintext client gets no PONG (TLS only)"

# 2. the adversarial cases
out="$(PY "$CLIENT")"; echo "$out" | grep '^FAIL' | head -n 10
rl="$(echo "$out" | tail -n 1)"
echo "$rl" | grep -qE '^live-cases: PASS [0-9]+ FAIL 0$' && ok "adversarial cases: $rl" || bad "adversarial cases: $rl"
for c in happy crash disjoint poison trim acl dedup deregister ackorder oom ownerlost claimcursor crashloop dlqfail nogroup sweep sweepstress claimpages dlqcrash stress; do echo "$out" | grep -q "^PASS $c:" || bad "case $c produced no PASS line (a silent skip)"; done

# 4. exporter scrape
PY "$CLIENT" scrape-seed | tail -n 1 | grep -q seeded && ok "scrape fixtures seeded" || bad "scrape fixtures"
vc admin ACL LOG RESET >/dev/null
sleep 2
docker exec "$EX" wget -qO- http://localhost:9121/metrics > "$S/scrape.txt" 2>/dev/null
grep -q '^redis_up 1' "$S/scrape.txt" && ok "scrape: redis_up 1" || bad "scrape: redis_up is not 1"
m=0; while IFS= read -r l; do
  l="${l%%#*}"; l="${l//[[:space:]]/}"; [ -z "$l" ] && continue
  m=$((m+1))
  grep -qE "^${l}(\{| )" "$S/scrape.txt" || bad "scrape lacks required metric $l"
done < "$SD/observability/required-metrics.txt"
ok "scrape compared with $m required metrics (absent ones are listed as FAIL above)"
aclog="$(vc admin ACL LOG | tr -d '\r')"
mon="$(printf '%s\n' "$aclog" | grep -A1 '^username$' | grep -c '^monitor$' || true)"
[ "${mon:-0}" = 0 ] && ok "monitor user produced no ACL denial during a scrape" || bad "monitor denied $mon time(s): $(printf '%s\n' "$aclog" | grep -A1 '^object$' | grep -v -e '^object$' -e '^--$' | tr '\n' ' ')"
grep -qE '^redis_stream_group_lag\{[^}]*stream="q:jobs"' "$S/scrape.txt" && ok "lag is exposed by the pinned exporter (redis_stream_group_lag), no sidecar needed" || bad "redis_stream_group_lag absent"
# an operator XDEL in the unread range makes the server's lag nil: the exporter must DROP the lag series while the group's
# other series stay (StreamsLagUnknown is exactly "last_delivered_id present, lag absent"; a rename in a later exporter turns this RED)
vc admin XADD q:jobs '*' idem xdel n 1 >/dev/null
vc admin XDEL q:jobs "$(vc admin XREVRANGE q:jobs + - COUNT 1 | head -n 1)" >/dev/null
docker exec "$EX" wget -qO- http://localhost:9121/metrics > "$S/scrape2.txt" 2>/dev/null
grep -qE '^redis_stream_group_last_delivered_id\{[^}]*stream="q:jobs"' "$S/scrape2.txt" && ! grep -qE '^redis_stream_group_lag\{[^}]*stream="q:jobs"' "$S/scrape2.txt" && ok "after an XDEL in the unread range the lag series is DROPPED and last_delivered_id stays (what StreamsLagUnknown reads)" || bad "XDEL scrape: lag series still present or last_delivered_id gone"

# 5. alert rules
RULES="$U/observability/alerts"
docker run --rm --init --cpus 1 --user 1000:1000 --memory 512m --entrypoint promtool -v "$RULES:/r:ro" "$PROM" check rules /r/streams.rules.yml >"$S/p1.txt" 2>&1 && ok "promtool check rules" || { bad "promtool check rules"; tail -n 5 "$S/p1.txt"; }
docker run --rm --init --cpus 1 --user 1000:1000 --memory 512m --entrypoint promtool -v "$RULES:/r:ro" "$PROM" test rules /r/streams.rules.test.yml >"$S/p2.txt" 2>&1 && ok "promtool test rules" || { bad "promtool test rules"; tail -n 8 "$S/p2.txt"; }
# the sweep's own series: a REAL failing sweep (library deleted on the server) then a real completing one, rendered by SweepMetrics, linted by promtool
PY "$CLIENT" metrics-sample > "$S/sweepm.txt" 2>&1
grep -q '^streams_janitor_sweep_failures_total 1$' "$S/sweepm.txt" && grep -qE '^streams_janitor_sweep_last_success_timestamp_seconds [0-9]+\.[0-9]+$' "$S/sweepm.txt" && ok "sweep metrics: a real failed sweep counted 1 failure, a real completed one set the last-success timestamp" || { bad "sweep metrics sample: $(head -c 300 "$S/sweepm.txt")"; }
docker run --rm -i --init --cpus 1 --user 1000:1000 --memory 256m --entrypoint promtool "$PROM" check metrics < "$S/sweepm.txt" >"$S/p3.txt" 2>&1 && ok "promtool check metrics accepts the sweep's exposition text" || { bad "promtool check metrics"; tail -n 4 "$S/p3.txt"; }
printf '# TYPE streams_ctl counter\nstreams_ctl 1\n' | docker run --rm -i --init --cpus 1 --user 1000:1000 --memory 256m --entrypoint promtool "$PROM" check metrics >/dev/null 2>&1 && bad "control: promtool check metrics accepted a counter without _total (the lint is not running)" || ok "control: promtool check metrics rejects a counter without _total"

fi

echo "cache-streams-live: PASS $pass FAIL $fail"
[ "$fail" = 0 ]
