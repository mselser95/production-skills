#!/usr/bin/env bash
# rabbitmq-selftest.sh - hermetic. Drives scripts/rabbitmq-check.sh over the REAL module files and
# over a mutated copy per rule. Each case: copy the tree, require the check GREEN on the
# unmutated copy (the control), apply ONE mutation, require the file actually changed, then
# require RED with the expected rule text. No docker, no network.
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
check=$here/scripts/rabbitmq-check.sh
if [ -f "$here/module.json" ]; then MANI=--manifest; echo "manifest cases: run"; else MANI=""; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0   # the repo-side guard reads only the announcement above
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pskl-rabbitmq-selftest.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0; k=0
t0=$SECONDS
# SELFTEST_ONLY=<regex> runs only the cases whose label (the case name; for an inline case the text after `ok   `) matches and FAILS when it matches none;
# an unselected case does none of its own work (the shared fixtures an inline group reads, a rendered definitions.json and the max-length samples, are
# still built: they are one cheap python call). SELFTEST_COUNT_ONLY=1 prints `would run: N ok` (N = every case the full run reports, the filter
# ignored) and exits 0 before any case executes. Every case registers through reg_ and reports exactly once (a skipped note counts as its report).
CNT=${SELFTEST_COUNT_ONLY:-}; N=0; S=0; skipped=0
sel() { [ -z "${SELFTEST_ONLY:-}" ] || [[ "$1" =~ $SELFTEST_ONLY ]]; }
reg_() { N=$((N+1)); [ -z "$CNT" ] || return 1; sel "$1" || return 1; S=$((S+1)); }
# sub1_ <text> <old> <new>: REPLY = text with the first literal old replaced. bash 3.2's ${t/"old"/new} costs ~13 s on a 19 KB text under a UTF-8 locale (it looks like a hang); prefix/suffix cuts do not.
sub1_() { case $1 in *"$2"*) REPLY=${1%%"$2"*}$3${1#*"$2"};; *) REPLY=$1;; esac; }
# suball_ <text> <old> <new>: the same for every occurrence (same cost reason).
suball_() { local t=$1 out=; while case $t in *"$2"*) :;; *) false;; esac; do out=$out${t%%"$2"*}$3; t=${t#*"$2"}; done; REPLY=$out$t; }
ok() { pass=$((pass+1)); echo "ok    $1"; }
no() { fail=$((fail+1)); echo "FAIL  $1"; }
# Bounded parallel fan-out (SELFTEST_JOBS, default 6) for the helpers case_, keep_, green_ and one_: each case works in its own copy ($tmp/c<k>, k reserved in the
# parent) and reports into $tmp/r<k>; flush_ waits for the workers, prints the results in registration order and tallies them. N, S and k stay in the parent.
JOBS=${SELFTEST_JOBS:-6}; WORKER=; RES=(); PIDS=()
par_() { # par_ <helper args>: in the parent register the case, reserve k, rerun the calling helper in the background and make it return; in the worker proceed
  local fn=${FUNCNAME[1]} kk
  [ -z "$WORKER" ] || return 0
  reg_ "$1" || return 1
  k=$((k+1)); kk=$k
  while [ "$(jobs -rp | wc -l)" -ge "$JOBS" ]; do wait -n 2>/dev/null || sleep 0.05; done
  ( WORKER=1; k=$((kk-1)); "$fn" "$@" >"$tmp/r$kk" 2>&1 ) &
  PIDS+=($!); RES+=("$tmp/r$kk"); return 1
}
flush_() {
  local f
  [ "${#PIDS[@]}" -eq 0 ] || wait ${PIDS[@]+"${PIDS[@]}"} 2>/dev/null
  for f in ${RES[@]+"${RES[@]}"}; do
    [ -f "$f" ] || continue
    cat "$f"; pass=$((pass+$(grep -c '^ok    ' "$f"))); fail=$((fail+$(grep -c '^FAIL  ' "$f"))); skipped=$((skipped+$(grep -c '^note  .*: skipped (' "$f")))
  done
  RES=(); PIDS=()
}
# live_ <pid>: 0 when the process is RUNNING. A killed process nobody reaped (a container whose pid 1 is no init) stays a zombie and kill -0 still
# answers for it, so a zombie ("Z" after the command in /proc/<pid>/stat) counts as gone. Without /proc (macOS) kill -0 is all there is, and there
# an init reaps. Pure bash: no tool to declare.
live_() { local s; kill -0 "$1" 2>/dev/null || return 1; [ -d /proc/self ] || return 0; s=$(<"/proc/$1/stat") 2>/dev/null || return 1; s=${s##*) }; case ${s%% *} in Z|X|x) return 1;; esac; return 0; }
NL=$'\n'

flush_
if reg_ "real module: check is green"; then
  out=$(bash "$check" ${MANI:+"$MANI"} "$here" 2>&1); rc=$?
  if [ $rc -eq 0 ]; then ok "real module: check is green"; else echo "$out" | tail -n 8; no "real module: check is green"; fi
fi

# ONE control copy, placed like every mutated copy (a sibling directory), checked green once;
# each case then copies the control and changes ONE file.
mkdir -p "$tmp/ctl"; [ -n "$CNT" ] || cp -R "$here/." "$tmp/ctl/"
# CLOCK: no case depends on today's date or on the real lock's literal. The control copy's lock is re-dated to UTC yesterday (releases 30 days
# before it); the staleness edges and the too-young releases are computed from today in UTC (python3 datetime, the clock the check reads).
# The first case above runs the REAL lock: it turns red when the real lock is more than 365 days old.
utc_minus() { python3 -I -c 'import datetime,sys;print(datetime.datetime.now(datetime.timezone.utc).date()-datetime.timedelta(days=int(sys.argv[1])))' "$1"; }
# lockdates <n>: a sed script that dates the lock n days ago (UTC) with both releases 30 days before it
lockdates() { echo "s/^verified_utc = .*/verified_utc = $(utc_minus "$1")/;s/^server.release_utc = .*/server.release_utc = $(utc_minus $(($1+30)))/;s/^cli.release_utc = .*/cli.release_utc = $(utc_minus $(($1+30)))/"; }
if [ -z "$CNT" ]; then lockc=$(sed -e "$(lockdates 1)" "$tmp/ctl/rabbitmq/image.lock"); printf '%s\n' "$lockc" > "$tmp/ctl/rabbitmq/image.lock"; fi
flush_
if reg_ "control copy (same placement as the mutants): green"; then
  if out=$(bash "$check" ${MANI:+"$MANI"} "$tmp/ctl" 2>&1); then ok "control copy (same placement as the mutants): green"; else echo "$out" | tail -n 5; no "control copy not green"; fi
fi

# case <name> <relative file> <@touch | @rm | @append:<text> | @sub:<old>=><new> | sed script> <expected RED text>
case_() {
  local name=$1 file=$2 op=$3 want=$4 d f c o nw
  par_ "$@" || return 0
  k=$((k+1)); d=$tmp/c$k; mkdir -p "$d"; cp -R "$tmp/ctl/." "$d/"
  f=$d/$file
  case $op in
    @touch) [ -e "$f" ] && { no "$name: file already exists"; return; }; mkdir -p "$(dirname "$f")"; : > "$f";;
    @rm) [ -e "$f" ] || { no "$name: nothing to remove"; return; }; rm -f "$f";;
    @sub:*) # replace the first occurrence, literally (no regex, no sed dialect)
      c=$(<"$f"); o=${op#@sub:}; o=${o%%=>*}; nw=${op#*=>}
      sub1_ "$c" "$o" "$nw"; printf '%s\n' "$REPLY" > "$f"
      if cmp -s "$f" "$tmp/ctl/$file"; then no "$name: mutation changed nothing"; return; fi;;
    @append:*) printf '%s\n' "${op#@append:}" >> "$f";;
    *) cp "$f" "$f.orig"; sed -e "$op" "$f.orig" > "$f"
       if cmp -s "$f" "$f.orig"; then no "$name: mutation changed nothing"; return; fi
       rm -f "$f.orig";;
  esac
  out=$(bash "$check" ${MANI:+"$MANI"} "$d" 2>&1); rc=$?
  if [ $rc -ne 0 ] && [[ $out == *"$want"* ]]; then ok "$name RED ($want)"
  else no "$name: rc=$rc, wanted '$want', got: $(echo "$out" | head -n 3 | tr '\n' '|')"; fi
  [ $rc -ne 0 ] && [[ $out == *"$want"* ]] && echo "MUTATION-RED: $name"
}

LK=rabbitmq/image.lock; CP=rabbitmq/compose.yml; CF=rabbitmq/conf/rabbitmq.conf; DF=rabbitmq/definitions/definitions.json
RU=rabbitmq/observability/alerts/rabbitmq.rules.yml; RT=rabbitmq/observability/alerts/rabbitmq.rules.test.yml; RB=rabbitmq/observability/RUNBOOK.md; RD=rabbitmq/README.md
# pins
case_ pins-latest         $LK 's/^server.tag = .*/server.tag = latest/' 'RED pins: server: tag is latest'
case_ pins-no-digest      $LK 's/^server.digest = .*/server.digest = sha256:abc/' 'RED pins: server: digest'
case_ pins-arch-digest    $LK 's/^server.digest.linux\/arm64 = .*/server.digest.linux\/arm64 = sha256:zz/' 'RED pins: server.digest.linux/arm64'
case_ pins-too-young      $LK "s/^server.release_utc = .*/server.release_utc = $(utc_minus 7)/" 'RED pins: server release is'
case_ pins-version-drift  $LK 's/^server.version = .*/server.version = 4.3.8/' 'RED pins: server.tag does not match'
case_ pins-prom-latest    $LK 's/^prometheus.tag = .*/prometheus.tag = latest/' 'RED pins: prometheus'
case_ compose-tag-drift   $CP '@sub:rabbitmq:4.4.1-alpine@sha256:c71e=>rabbitmq:4.4.0-alpine@sha256:c71e' 'RED compose-lock'
# compose hardening (the broker block only: volume-init has its own read_only / cap_drop)
case_ hardening-root      $CP '/user: "\${RABBITMQ_UID/d' 'RED hardening'
case_ hardening-rw-rootfs $CP '/^  rabbitmq:/,$ s/read_only: true/read_only: false/' 'RED hardening'
case_ hardening-caps      $CP '/^  rabbitmq:/,$ s/cap_drop: \[ALL\]/cap_drop: []/' 'RED hardening'
case_ hardening-nnp       $CP '/^  rabbitmq:/,$ s/no-new-privileges:true/no-new-privileges:false/' 'RED hardening'
case_ hardening-pids      $CP '/pids_limit: 600/d' 'RED hardening'
case_ hardening-cpus      $CP '/cpus: 2/d' 'RED hardening'
case_ hardening-memory    $CP '/mem_limit:/d' 'RED hardening'
case_ hardening-health    $CP '/healthcheck:/d' 'RED hardening'
case_ hardening-privileged $CP "@sub:+S 2:2\"=>+S 2:2\"${NL}    privileged: true" 'RED hardening: privileged'
case_ hardening-secret-rw $CP '@sub:/run/secrets/ca.pem:ro=>/run/secrets/ca.pem' 'RED hardening: secret mount is not read-only'
case_ hardening-initcaps  $CP '@sub:cap_add: [CHOWN]=>cap_add: [SYS_ADMIN]' 'RED hardening: volume-init'
case_ port-all-ifaces     $CP '@sub:"127.0.0.1:${RABBITMQ_AMQPS_HOST_PORT:-5671}:5671"=>"5671:5671"' 'RED exposure'
case_ port-metrics        $CP '@sub:"127.0.0.1:${RABBITMQ_MGMT_HOST_PORT:-15671}:15671"=>"127.0.0.1:15692:15692"' 'RED exposure'
case_ port-plaintext-amqp $CP '@sub:"127.0.0.1:${RABBITMQ_MGMT_HOST_PORT:-15671}:15671"=>"127.0.0.1:5672:5672"' 'RED exposure'
case_ env-password        $CP "@sub:+S 2:2\"=>+S 2:2\"${NL}      RABBITMQ_DEFAULT_PASS: x" 'RED secrets'
case_ env-cookie          $CP "@sub:+S 2:2\"=>+S 2:2\"${NL}      MY_ERLANG_COOKIE: x" 'RED secrets: environment'
case_ auth-write-default-exchange $DF '@sub:"write": "^orders\\.ex$"=>"write": "^amq\\.default$"' 'RED definitions-auth: user app permissions'
case_ auth-read-widened   $DF '@sub:"read": "^orders\\.work$"}=>"read": "^orders\\.work$|^orders\\.dead$"}' 'RED definitions-auth'
case_ auth-monitor-write  $DF '@sub:{"user": "monitor", "vhost": "app", "configure": "^$", "write": "^$"=>{"user": "monitor", "vhost": "app", "configure": "^$", "write": "^orders\\.ex$"' 'RED definitions-auth: user monitor permissions'
case_ auth-extra-user     $DF '@sub:{"user": "monitor", "vhost": "app"=>{"user": "worker2", "vhost": "app", "configure": "^$", "write": "^$", "read": "^$"}, {"user": "monitor", "vhost": "app"' 'RED definitions-auth: user worker2'
case_ closed-extra-binding $DF '@sub:{"source": "orders.dlx", "vhost": "app"=>{"source": "orders.ex", "vhost": "app", "destination": "orders.dead", "destination_type": "queue", "routing_key": "orders.created", "arguments": {}}, {"source": "orders.dlx", "vhost": "app"' 'RED definitions-schema: the bindings must be exactly'
case_ closed-e2e-binding  $DF '@sub:{"source": "orders.dlx", "vhost": "app"=>{"source": "orders.ex", "vhost": "app", "destination": "orders.dlx", "destination_type": "exchange", "routing_key": "x", "arguments": {}}, {"source": "orders.dlx", "vhost": "app"' 'RED definitions-schema: the bindings must be exactly'
case_ closed-extra-exchange $DF '@sub:{"name": "orders.dlx", "vhost": "app", "type": "direct"=>{"name": "orders.extra", "vhost": "app", "type": "direct", "durable": true, "auto_delete": false, "internal": false, "arguments": {}}, {"name": "orders.dlx", "vhost": "app", "type": "direct"' 'RED definitions-schema: the exchanges must be exactly'
case_ closed-extra-queue  $DF '@sub:{"name": "orders.dead", "vhost": "app", "durable": true=>{"name": "orders.extra", "vhost": "app", "durable": true, "auto_delete": false, "arguments": {"x-queue-type": "quorum"}}, {"name": "orders.dead", "vhost": "app", "durable": true' 'RED definitions-schema: the queues must be exactly'
case_ closed-extra-policy $DF '@sub:{"vhost": "app", "name": "orders-dead"=>{"vhost": "app", "name": "extra", "pattern": "^x$", "apply-to": "queues", "priority": 1, "definition": {"max-length": 1}}, {"vhost": "app", "name": "orders-dead"' 'RED definitions-schema: the policies must be exactly'
case_ defs-shovel-parameter $DF '@sub:"parameters": [],=>"parameters": [{"component": "shovel", "name": "s", "vhost": "app", "value": {"src-uri": "amqp://", "src-queue": "orders.work", "dest-uri": "amqp://", "dest-queue": "orders.dead"}}],' 'RED definitions-schema: parameters'
case_ defs-global-parameter $DF '@sub:"global_parameters": [],=>"global_parameters": [{"name": "cluster_name", "value": "x"}],' 'RED definitions-schema: global_parameters'
case_ plugins-shovel      rabbitmq/conf/enabled_plugins 's/prometheus\]/prometheus,rabbitmq_shovel]/' 'RED plugins'
case_ plugins-federation  rabbitmq/conf/enabled_plugins 's/prometheus\]/prometheus,rabbitmq_federation]/' 'RED plugins'
case_ env-file            $CP "@sub:    hostname: rabbitmq=>    hostname: rabbitmq${NL}    env_file: [.env]" 'RED secrets: compose uses env_file'
case_ env-key-outside-allowlist $CP "@sub:+S 2:2\"=>+S 2:2\"${NL}      RABBITMQ_NODENAME: x" 'RED secrets: environment key RABBITMQ_NODENAME'
case_ queue-arg-dlx       $DF '@sub:"arguments": {"x-queue-type": "quorum"}},=>"arguments": {"x-queue-type": "quorum", "x-dead-letter-exchange": "amq.direct"}},' 'RED definitions-schema: queue orders.work arguments'
case_ queue-arg-limit     $DF '@sub:"arguments": {"x-queue-type": "quorum"}},=>"arguments": {"x-queue-type": "quorum", "x-delivery-limit": -1}},' 'RED definitions-schema: queue orders.work arguments'
case_ policy-wide-pattern $DF '@sub:"pattern": "^orders\\.dead$"=>"pattern": ".*"' 'RED definitions-schema: policy orders-dead must be exactly'
case_ policy-priority-tie $DF '@sub:"apply-to": "queues", "priority": 10,=>"apply-to": "queues", "priority": 11,' 'RED definitions-schema: policy orders-work must be exactly'
case_ policy-applyto-all  $DF '@sub:"pattern": "^orders\\.dead$", "apply-to": "queues"=>"pattern": "^orders\\.dead$", "apply-to": "all"' 'RED definitions-schema: policy orders-dead must be exactly'
case_ policy-def-drift    $DF '@sub:"max-length": 10000,=>"max-length": 20000,' 'RED definitions-schema: policy orders-work must be exactly'
case_ tags-app-monitoring $DF '@sub:"hashing_algorithm": "rabbit_password_hashing_sha256", "tags": []},=>"hashing_algorithm": "rabbit_password_hashing_sha256", "tags": ["monitoring"]},' 'RED definitions-auth: user app tags'
case_ env-list-form       $CP "@sub:    environment:=>    environment:${NL}      - RABBITMQ_NODENAME=x" 'RED secrets: environment key RABBITMQ_NODENAME'
case_ vhost-second        $DF '@sub:{"name": "app", "metadata"=>{"name": "app2", "metadata": {"default_queue_type": "quorum"}}, {"name": "app", "metadata"' 'RED definitions-schema: the vhosts must be exactly'
case_ perm-second-vhost   $DF '@sub:{"user": "app", "vhost": "app", "configure"=>{"user": "app", "vhost": "app2", "configure"' 'RED definitions-auth: user app has permissions on vhost app2'
# conf
case_ conf-dup-watermark  $CF '@append:vm_memory_high_watermark.absolute = 512MiB' 'RED conf-strict: conf/rabbitmq.conf has key'
case_ conf-semicolon      $CF '@sub:heartbeat = 30=>heartbeat = 30; loopback_users.guest = false' 'RED conf-strict'
case_ conf-comma          $CF '@sub:heartbeat = 30=>heartbeat = 30, x' 'RED conf-strict'
case_ conf-inline-comment $CF '@sub:heartbeat = 30=>heartbeat = 30 # x' 'RED conf-strict'
case_ conf-cr            $CF "@sub:heartbeat = 30=>heartbeat = 30$(printf '\r')" 'RED conf-strict'
case_ conf-loopback-users $CF '@append:loopback_users.guest = false' 'RED conf-strict: unknown or forbidden key loopback_users.guest'
case_ conf-default-pass   $CF '@append:default_pass = secret' 'RED conf-strict: unknown or forbidden key default_pass'
case_ conf-tcp-listener   $CF '@append:listeners.tcp.default = 5672' 'RED conf-strict: unknown or forbidden key listeners.tcp.default'
case_ conf-classic-default $CF '@sub:default_queue_type = quorum=>default_queue_type = classic' 'RED conf-required'
case_ conf-tcp-not-none   $CF '@sub:listeners.tcp = none=>listeners.tcp = 127.0.0.1:5672' 'RED conf-required'
case_ conf-no-tls-listener $CF '/^listeners.ssl.default/d' 'RED conf-required: conf/rabbitmq.conf lacks listeners.ssl.default'
case_ conf-old-tls       $CF '@sub:ssl_options.versions.2 = tlsv1.2=>ssl_options.versions.2 = tlsv1.1' 'RED conf-required'
case_ conf-mgmt-no-tls   $CF '/^management.ssl.port/d' 'RED conf-required: conf/rabbitmq.conf lacks management.ssl.port'
case_ conf-no-import     $CF '/^definitions.import_backend/d' 'RED conf-required'
case_ conf-no-watermark  $CF '/^vm_memory_high_watermark.absolute/d' 'RED conf-required: conf/rabbitmq.conf lacks vm_memory_high_watermark'
case_ conf-watermark-fraction $CF '@sub:vm_memory_high_watermark.absolute = 768MiB=>vm_memory_high_watermark.absolute = 2GiB' 'RED conf-required: vm_memory_high_watermark.absolute'
case_ conf-disk-below-mem $CF '@sub:disk_free_limit.absolute = 1GB=>disk_free_limit.absolute = 100MB' 'RED conf-required: disk_free_limit'
case_ conf-no-consumer-timeout $CF '/^consumer_timeout/d' 'RED conf-required: conf/rabbitmq.conf lacks consumer_timeout'
case_ conf-consumer-timeout-0 $CF '@sub:consumer_timeout = 600000=>consumer_timeout = 0' 'RED conf-required: consumer_timeout'
case_ conf-message-size-0 $CF '@sub:max_message_size = 1048576=>max_message_size = 0' 'RED conf-required: max_message_size'
case_ plugins-extra       rabbitmq/conf/enabled_plugins 's/prometheus\]/prometheus,rabbitmq_stomp]/' 'RED plugins'
# definitions: schema, dead-letter, auth
case_ defs-classic-queue  $DF '@sub:"arguments": {"x-queue-type": "quorum"}},=>"arguments": {"x-queue-type": "classic"}},' 'RED definitions-schema'
case_ defs-duplicate-key  $DF '@sub:"rabbit_version": "4.4.1",=>"rabbit_version": "4.4.1", "rabbit_version": "4.4.0",' 'RED definitions-schema: duplicate key'
case_ defs-unknown-key    $DF '@sub:"topic_permissions": [],=>"topic_permissions": [], "bogus": 1,' 'RED definitions-schema: unknown top-level'
case_ defs-not-durable    $DF '@sub:"durable": true, "auto_delete": false, "internal": false=>"durable": false, "auto_delete": false, "internal": false' 'RED definitions-schema'
case_ defs-ha-mode        $DF '@sub:"max-length": 100000,=>"ha-mode": "all", "max-length": 100000,' 'RED definitions-schema: policy'
case_ defs-default-vhost  $DF '@sub:{"name": "app", "metadata"=>{"name": "/"}, {"name": "app", "metadata"' 'RED definitions-schema: the default vhost'
case_ dlq-no-strategy     $DF '@sub:, "dead-letter-strategy": "at-least-once"=>' 'RED definitions-dlq'
case_ dlq-drop-head       $DF '@sub:"overflow": "reject-publish",=>"overflow": "drop-head",' 'RED definitions-dlq'
case_ dlq-limit-infinite  $DF '@sub:"delivery-limit": 5=>"delivery-limit": -1' 'RED definitions-dlq: queue orders.work: delivery-limit'
case_ dlq-no-binding      $DF '@sub:"routing_key": "orders.dead"=>"routing_key": "orders.other"' 'RED definitions-dlq'
case_ dlq-undeclared-dlx  $DF '@sub:"dead-letter-exchange": "orders.dlx"=>"dead-letter-exchange": "orders.nodlx"' 'RED definitions-dlq'
case_ dlq-unbounded       $DF '@sub:"max-length": 10000, =>' 'RED definitions-dlq: queue orders.work has no effective max-length'
case_ dlq-policy-drift    $DF '@sub:"pattern": "^orders\\.work$"=>"pattern": "^orders\\.workx$"' 'RED definitions-dlq'
case_ auth-guest          $DF '@sub:{"name": "admin", "password_hash"=>{"name": "guest", "password_hash": "@HASH:guest@", "hashing_algorithm": "rabbit_password_hashing_sha256", "tags": []}, {"name": "admin", "password_hash"' 'RED definitions-auth: user guest'
case_ auth-plaintext      $DF '@sub:"password_hash": "@HASH:app@"=>"password": "hunter2", "password_hash": "@HASH:app@"' 'RED definitions-auth: user app: password_hash'
case_ auth-real-hash      $DF '@sub:"@HASH:monitor@"=>"abcDEF123="' 'RED definitions-auth: user monitor'
case_ auth-configure-all  $DF '@sub:{"user": "app", "vhost": "app", "configure": "^$"=>{"user": "app", "vhost": "app", "configure": ".*"' 'RED definitions-auth: user app: configure'
case_ auth-write-wild     $DF '@sub:"write": "^orders\\.ex$"=>"write": ".*"' 'RED definitions-auth: user app: write'
case_ auth-write-dlx      $DF '@sub:"write": "^orders\\.ex$"=>"write": "^orders\\.d.*$"' 'RED definitions-auth'
case_ auth-read-dead      $DF '@sub:"read": "^orders\\.work$"}=>"read": "^orders\\.dead$"}' 'RED definitions-auth: user app may read the dead-letter queue'
case_ auth-no-admin-tag   $DF '@sub:"tags": ["administrator"]=>"tags": []' 'RED definitions-auth: no admin'
case_ auth-app-tagged     $DF '@sub:"hashing_algorithm": "rabbit_password_hashing_sha256", "tags": []},=>"hashing_algorithm": "rabbit_password_hashing_sha256", "tags": ["management"]},' 'RED definitions-auth: user app has tags'
case_ auth-no-permission  $DF '@sub:{"user": "monitor", "vhost": "app", "configure": "^$", "write": "^$", "read": "^$"}=>{"user": "monitor", "vhost": "nowhere", "configure": "^$", "write": "^$", "read": "^$"}' 'RED definitions-auth'
# secrets
case_ secrets-stray-file  rabbitmq/secrets/app_password '@touch' 'RED closed-world: unexpected file'
case_ secrets-cookie      rabbitmq/.erlang.cookie '@touch' 'RED secrets: key material'
# the header is assembled at run time: no shipped file may carry a literal key block (the redis SEC-KEY scan covers the whole repo)
PEMH=PRIV; PEMH+=ATE
case_ secrets-pem         $RD "@append:-----BEGIN $PEMH KEY-----" 'RED secrets: PEM block'
case_ secrets-env-file    rabbitmq/.env '@touch' 'RED secrets: .env committed'
case_ secrets-umask       rabbitmq/bootstrap/gen-secrets.sh 's/^umask 077/umask 022/' 'RED secrets'
case_ secrets-0644        rabbitmq/bootstrap/gen-secrets.sh 's/chmod 600 "\$out"\/\*/chmod 644 "$out"\/*/' 'RED secrets'
case_ secrets-dir-755     rabbitmq/bootstrap/gen-secrets.sh 's/chmod 700 "\$out"/chmod 755 "$out"/' 'RED secrets'
case_ secrets-argv        scripts/rabbitmq-live.sh '@append:docker exec x rabbitmqctl add_user u --password hunter2' 'RED secrets: scripts/rabbitmq-live.sh'
# alerts, metrics, runbook
case_ alert-metric-unlisted $RU 's/rabbitmq_alarms_memory_used_watermark/rabbitmq_bogus_metric/g' 'RED alert-metric'
case_ alert-untested      $RT 's/alertname: RabbitDown,/alertname: Other,/g' 'RED alert-tested: RabbitDown has no FIRING'
case_ alert-no-quiet      $RT 's/alertname: RabbitDown, exp_alerts: \[\]/alertname: Other, exp_alerts: []/' 'RED alert-tested: RabbitDown has no QUIET'
# an exp_alerts nobody STATED (omitted, null, ~) is one finding per alert; `[ ]` and a trailing comment are still quiet cases
keep_() { # keep_ <name> <file> <old> <new>: a LEGITIMATE respelling (literal, every occurrence); the check must stay green
  local name=$1 file=$2 d c o; par_ "$@" || return 0; k=$((k+1)); d=$tmp/c$k; mkdir -p "$d"; cp -R "$tmp/ctl/." "$d/"; c=$(<"$d/$file")
  [[ $c == *"$3"* ]] || { no "$name: anchor not found"; return; }
  suball_ "$c" "$3" "$4"; printf '%s\n' "$REPLY" > "$d/$file"; o=$(bash "$check" ${MANI:+"$MANI"} "$d" 2>&1)
  if [ $? -eq 0 ]; then ok "$name GREEN"; else no "$name: a legitimate respelling went red: $(echo "$o" | head -n 2 | tr '\n' '|')"; fi
}
RQ='alertname: RabbitDown, exp_alerts: []}'
case_ alert-undecl-omitted $RT "@sub:$RQ=>$RQ${NL}      - {eval_time: 4m, alertname: RabbitDown}" 'RabbitDown: 1 promtool case(s) with no exp_alerts value'
case_ alert-undecl-null    $RT "@sub:$RQ=>$RQ${NL}      - {eval_time: 4m, alertname: RabbitDown, exp_alerts: null}" 'RabbitDown: 1 promtool case(s) with no exp_alerts value'
case_ alert-undecl-tilde   $RT "@sub:$RQ=>$RQ${NL}      - {eval_time: 4m, alertname: RabbitDown, exp_alerts: ~}" 'RabbitDown: 1 promtool case(s) with no exp_alerts value'
keep_ quiet-space          $RT 'exp_alerts: []}' 'exp_alerts: [ ]}'
keep_ quiet-comment        $RT 'exp_alerts: []}' 'exp_alerts: []}  # quiet'
case_ alert-no-runbook    $RB 's/^## RabbitDown$/## Other/' 'RED alert-runbook: RUNBOOK.md has no section for RabbitDown'
case_ alert-no-annotation $RU 's/RUNBOOK.md#RabbitDown/RUNBOOK.md#Other/' 'RED alert-runbook: RabbitDown lacks'
case_ alert-by-no-job     $RU 's/by (job, instance) (rabbitmq_alarms_memory_used_watermark)/by (instance) (rabbitmq_alarms_memory_used_watermark)/' 'RED alert-by'
case_ alert-bare-agg      $RU 's/max by (job, instance) (rabbitmq_alarms_free_disk_space_watermark)/max(rabbitmq_alarms_free_disk_space_watermark)/' 'RED alert-by'
case_ alert-without       $RU 's/sum by (job) (rabbitmq_channel_messages_unconfirmed)/sum without (instance) (rabbitmq_channel_messages_unconfirmed)/' 'RED alert-by'
case_ hardening-comment-decoy $CP '/^  rabbitmq:/,$ s/^    read_only: true/    # read_only: true/' 'RED hardening'
case_ metrics-gutted      rabbitmq/observability/required-metrics.txt '2,$d' 'RED metrics'
case_ alerts-too-few      $RU '/^      - alert: RabbitFileDescriptorsHigh/,$d' 'RED alerts: 3 alerts'
# docs, make, wiring, closed world, manifest
case_ docs-no-section     $RD 's/^## What is NOT proven/## Other/' 'RED docs'
case_ docs-no-phrase      $RD 's/idempotent/tolerant/g' 'RED docs: README must state'
case_ docs-key-unexplained $RD 's/`heartbeat`/heartbeat/' 'RED docs: README Settings table does not explain heartbeat'
case_ docs-auto-ack       $RD '@append:ch.basic_consume(q, cb, auto_ack=True)' 'RED consumer-examples'
case_ make-no-verify      rabbitmq/Makefile 's/^verify:/verifyx:/' 'RED make'
case_ make-up-no-freshness rabbitmq/Makefile '@sub:rabbitmq_defs.py fresh=>true' 'RED make'
case_ live-no-restart     scripts/rabbitmq-live.sh '@sub:docker kill=>docker stop' 'RED live-wiring'
case_ live-no-metrics     scripts/rabbitmq-live.sh 's/required-metrics.txt/other.txt/g' 'RED live-wiring'
case_ probe-no-poison     scripts/amqp_probe.py 's/"poison"/"poisonx"/g' 'RED live-wiring: amqp_probe.py lacks the scenario poison'
case_ closed-extra-file   rabbitmq/notes.txt '@touch' 'RED closed-world: unexpected file'
case_ closed-missing-script scripts/rabbitmq-verify.sh '@rm' 'RED closed-world: missing script'
case_ closed-missing-conf rabbitmq/conf/rabbitmq.conf '@rm' 'RED closed-world: missing file'
if [ -n "$MANI" ]; then
  case_ manifest-wrong-id module.json 's/"id": "rabbitmq"/"id": "zz"/' 'RED manifest'
fi

# ---- second pass: the client pin, the live drills' wiring, the probe discipline -----------------------------------
LV=scripts/rabbitmq-live.sh; PR=scripts/amqp_probe.py
case_ pins-cli-latest     $LK 's/^cli.tag = .*/cli.tag = latest/' 'RED pins: cli: tag is latest'
case_ pins-cli-no-digest  $LK 's/^cli.digest = .*/cli.digest = sha256:abc/' 'RED pins: cli: digest'
case_ pins-cli-arch       $LK 's/^cli.digest.linux\/arm64 = .*/cli.digest.linux\/arm64 = sha256:zz/' 'RED pins: cli.digest.linux/arm64'
case_ pins-cli-arch-gone  $LK '/^cli.digest.linux\/amd64/d' 'RED pins: cli.digest.linux/amd64 missing'
case_ pins-cli-removed    $LK '/^cli\./d' 'RED pins: cli: image or tag missing'
case_ pins-cli-too-young  $LK "s/^cli.release_utc = .*/cli.release_utc = $(utc_minus 7)/" 'RED pins: cli (client) image is'
case_ live-client-env     $LV '@append:img=${RABBITMQ_LIVE_CLIENT_IMAGE:-}' 'RED pins: rabbitmq-live.sh takes its client image from the environment'
case_ live-client-not-lock $LV 's/cli\.digest/other.digest/g' 'RED pins: rabbitmq-live.sh does not build the client image from cli.digest'
case_ live-client-no-refusal $LV 's/@sha256:/@sha999:/g' 'RED pins: rabbitmq-live.sh no longer refuses a client image'
case_ live-drill-undefined $LV 's/drill "overflow: publishes beyond max-length are NACKED (reject-publish) and the client surfaces it" d_nack/drill "overflow" d_nackx/' 'RED live-wiring: rabbitmq-live.sh calls d_nackx, which it does not define'
case_ live-drill-never-run $LV '/^  mutants-authz) part_mutants_authz;;$/d' 'RED live-wiring: rabbitmq-live.sh defines part_mutants_authz but never invokes it'
case_ live-syntax-error   $LV '@append:if then fi fi )' 'RED live-wiring: scripts/rabbitmq-live.sh does not parse (bash -n)'
case_ live-no-nack-drill  $LV 's/cl nack /cl nackx /' 'RED live-wiring: rabbitmq-live.sh no longer runs the overflow nack drill'
case_ live-no-prefetch-drill $LV 's/cl prefetch /cl prefetchx /' 'RED live-wiring: rabbitmq-live.sh no longer runs the prefetch drill'
case_ live-no-crash-drill $LV 's/cl crash /cl crashx /' 'RED live-wiring: rabbitmq-live.sh no longer runs the consumer-crash'
case_ live-no-authz-drill $LV 's/cl authz /cl authzx /' 'RED live-wiring: rabbitmq-live.sh no longer runs the app authorisation drill'
case_ live-no-monitor-drill $LV 's/cl monitor /cl monitorx /' 'RED live-wiring: rabbitmq-live.sh no longer runs the monitor authorisation drill'
case_ live-no-policy-mutants $LV 's/^part_mutants() {/part_mutantsx() {/' 'RED live-wiring: rabbitmq-live.sh no longer runs the policy live mutants'
case_ live-no-restore     $LV 's/import_definitions/import_defs/g' 'RED live-wiring: rabbitmq-live.sh no longer runs the restore'
case_ live-mutant-dropped-policy $LV '/expect_red "policy overflow drop-head"/d;/expect_red "policy removed"/d;/expect_red "queue/d' 'RED live-wiring: part_mutants() has fewer than 2 policy mutants restored by restore_queue'
case_ live-mutant-dropped-prefetch $LV '/expect_red "prefetch drill/d' 'RED live-wiring: part_mutants_prefetch() has no live mutant for d_prefetch'
case_ live-mutant-dropped-dedup $LV '/expect_red "crash drill/d' 'RED live-wiring: part_mutants_consumers() has no live mutant for d_crash'
case_ live-policy-limit-drift $DF '@sub:"delivery-limit": 5=>"delivery-limit": 4' 'RED live-policy: rabbitmq-live.sh policy_ok does not expect {<<"delivery-limit">>, 4}'
case_ live-policy-overflow-drift $LV '@sub:{<<"overflow">>, reject-publish}=>{<<"overflow">>, drop-head}' 'RED live-policy: rabbitmq-live.sh policy_ok does not expect {<<"overflow">>, reject-publish}'
case_ probe-poison-no-qos $PR '/^    c.qos(a.prefetch)  /d' 'RED consumer-prefetch: amqp_probe.py sc_poison consumes and no function'
case_ probe-crash-no-confirms $PR "@sub:    p.confirm_select()${NL}    for m in ids:=>    for m in ids:" 'RED publisher-confirms: amqp_probe.py sc_crash publishes and no function'
case_ probe-auto-ack      $PR '@sub:shortstr(ctag) + b"\x00"=>shortstr(ctag) + b"\x02"' 'RED consumer-ack'
case_ probe-no-crash      $PR 's/"crash"/"crashx"/g' 'RED live-wiring: amqp_probe.py lacks the scenario crash'
case_ probe-no-reshape    $PR 's/"reshape"/"reshapex"/g' 'RED live-wiring: amqp_probe.py lacks the scenario reshape'

# green controls: an HONEST variant of each new rule must stay green (a rule that rejects correct code is as bad as a hole)
green_() {
  local name=$1 d out rc f1=$2 op1=$3 f2=${4:-} op2=${5:-}
  par_ "$@" || return 0
  k=$((k+1)); d=$tmp/c$k; mkdir -p "$d"; cp -R "$tmp/ctl/." "$d/"
  for pair in "$f1|$op1" "$f2|$op2"; do
    [ -n "${pair%%|*}" ] || continue
    cp "$d/${pair%%|*}" "$d/x.orig"
    case ${pair#*|} in
      @append:*) printf '%s\n' "${pair#*|}" | sed 's/^@append://' >> "$d/${pair%%|*}";;
      @sub:*) c=$(<"$d/${pair%%|*}"); o=${pair#*|}; o=${o#@sub:}; nw=${o#*=>}; o=${o%%=>*}; sub1_ "$c" "$o" "$nw"; printf '%s\n' "$REPLY" > "$d/${pair%%|*}";;
      *) sed -e "${pair#*|}" "$d/x.orig" > "$d/${pair%%|*}";;
    esac
    if cmp -s "$d/${pair%%|*}" "$d/x.orig"; then rm -f "$d/x.orig"; no "$name: mutation changed nothing"; return; fi
    rm -f "$d/x.orig"
  done
  out=$(bash "$check" ${MANI:+"$MANI"} "$d" 2>&1); rc=$?
  if [ $rc -eq 0 ] && [[ $out == *"rabbitmq-check: FAIL 0"* ]]; then ok "$name stays green"
  else no "$name: rejected an honest variant: $(echo "$out" | head -n 3 | tr '\n' '|')"; fi
}
BUMP='s/^cli.tag = .*/cli.tag = 3.14-alpine/;s/^cli.digest = .*/cli.digest = sha256:'$(printf 'a%.0s' $(seq 1 64))'/'
green_ ctl-cli-bump       $LK "$BUMP"
green_ ctl-live-policy-stricter $LV 's/{<<"overflow">>, reject-publish}'"'"'/{<<"overflow">>, reject-publish}'"'"' '"'"'{<<"max-length">>, 10000}'"'"'/'
green_ ctl-live-env-in-comment $LV '@append:# RABBITMQ_LIVE_CLIENT_IMAGE is gone: the client comes from image.lock'
green_ ctl-probe-new-honest-scenario $PR '@append:def sc_extra(a, r):
    c = open_conn(a)
    c.confirm_select()
    c.publish("orders.ex", "orders.created", b"x")
    c.qos(1)
    c.consume("orders.work")'


# ---- review round: the drills and lanes must be CALLED (not only mentioned), AST probe rules, staleness, definitions parsing ----------------------
case_ wire-drill-nack-dropped    $LV '/^  drill ".*" d_nack/d'    'RED live-wiring: part_drills() does not run the drill d_nack'
case_ wire-drill-poison-dropped  $LV '/^  drill ".*" d_poison/d'  'RED live-wiring: part_drills() does not run the drill d_poison'
case_ wire-drill-prefetch-dropped $LV '/^  drill ".*" d_prefetch/d' 'RED live-wiring: part_drills() does not run the drill d_prefetch'
case_ wire-drill-crash-dropped   $LV '/^  drill ".*" d_crash/d'   'RED live-wiring: part_drills() does not run the drill d_crash'
case_ wire-drill-authz-dropped   $LV '/^  drill ".*" d_authz/d'   'RED live-wiring: part_drills() does not run the drill d_authz'
case_ wire-drill-monitor-dropped $LV '/^  drill ".*" d_monitor/d' 'RED live-wiring: part_drills() does not run the drill d_monitor'
case_ wire-lane-out-of-all       $LV 's/part_alarm; down; part_drills;;/part_alarm;;/' 'RED live-wiring: the `all` part no longer runs part_drills'
case_ wire-lane-alarm-out-of-all $LV 's/part_delivery; down; part_alarm;/part_delivery;/' 'RED live-wiring: the `all` part no longer runs part_alarm'
case_ wire-dispatch-drills       $LV 's/^  drills) part_drills;;/  drills) true;;/' 'RED live-wiring: rabbitmq-live.sh no longer dispatches the part drills to part_drills'
case_ wire-dispatch-authz        $LV 's/^  mutants-authz) part_mutants_authz;;/  mutants-authz) true;;/' 'RED live-wiring: rabbitmq-live.sh no longer dispatches the part mutants-authz'
case_ wire-mutant-nack-dropped   $LV '/expect_red "nack drill/d'    'RED live-wiring: part_mutants_drills() has no live mutant for d_nack'
case_ wire-mutant-poison-dropped $LV '/expect_red "poison drill/d'  'RED live-wiring: part_mutants_drills() has no live mutant for d_poison'
case_ wire-mutant-authz-dropped  $LV '/expect_red "authz drill/d'   'RED live-wiring: part_mutants_authz() has no live mutant for d_authz'
case_ wire-mutant-monitor-dropped $LV '/expect_red "monitor drill/d' 'RED live-wiring: part_mutants_authz() has no live mutant for d_monitor'
case_ wire-mutant-policy-one-dropped $LV '/expect_red "policy removed"/d' 'RED live-wiring: part_mutants() has fewer than 5 policy mutants restored by restore_defs'
case_ wire-mutant-moved-to-comment $LV 's/^  expect_red "nack drill/  # expect_red "nack drill/' 'RED live-wiring: part_mutants_drills() has no live mutant for d_nack'
case_ probe-helper-consume-no-qos $PR '@append:def helper_consume(c):
    c.consume("orders.work")


def sc_x(a, r):
    c = open_conn(a)
    helper_consume(c)' 'RED consumer-prefetch: amqp_probe.py helper_consume consumes and no function'
case_ probe-publish-no-confirms $PR '@append:def sc_z(a, r):
    c = open_conn(a)
    c.publish("orders.ex", "orders.created", b"x")' 'RED publisher-confirms: amqp_probe.py sc_z publishes and no function'
case_ probe-ack-bits-gone $PR 's/shortstr(ctag) + b"\\x00" + table/shortstr(ctag) + table/' 'RED consumer-ack: amqp_probe.py Conn.consume must send the basic.consume bits octet with no-ack = 0 (manual ack); found none'
case_ probe-noack-with-exclusive $PR 's/shortstr(ctag) + b"\\x00"/shortstr(ctag) + b"\\x06"/' 'RED consumer-ack'
green_ ctl-helper-consume-qos-in-caller $PR '@append:def helper_consume(c):
    c.consume("orders.work")


def sc_x(a, r):
    c = open_conn(a)
    c.qos(2)
    helper_consume(c)'
green_ ctl-helper-qos-in-callee $PR '@append:def helper_qos(c):
    c.qos(1)


def sc_y(a, r):
    c = open_conn(a)
    helper_qos(c)
    c.consume("orders.work")'
green_ ctl-publisher-with-transactions $PR '@append:def sc_tx(a, r):
    c = open_conn(a)
    c.tx_select()
    c.publish("orders.ex", "orders.created", b"x")'
green_ ctl-consume-tag-renamed $PR 's/ctag/consumer_tag/g'
green_ ctl-consume-exclusive-bit $PR 's/shortstr(ctag) + b"\\x00"/shortstr(ctag) + b"\\x04"/'
# the readers tolerate style variants (brace on its own line, an arm split over lines) and ignore quoted copies of the lines they look for
green_ ctl-style-brace-own-line $LV "@sub:part_drills() {=>part_drills()${NL}{"
green_ ctl-style-all-arm-split  $LV "@sub:  all) part_auth;=>  all)${NL}  part_auth;"
green_ ctl-style-drill-line-indented-more $LV "@sub:  drill \"overflow=>    drill \"overflow"
case_ wire-drill-in-echo-string $LV "s/^  drill \(\".*\" d_nack\)\$/  echo 'drill \1'/" 'RED live-wiring: part_drills() does not run the drill d_nack'
case_ wire-drill-in-dq-string   $LV "s/^  drill \(\".*\" d_crash\)\$/  echo \"drill \\\\\1\"/" 'RED live-wiring: part_drills() does not run the drill d_crash'
case_ wire-all-lane-in-string   $LV "s/part_alarm; down; part_drills;;/part_alarm; echo 'part_drills';;/" 'RED live-wiring: the `all` part no longer runs part_drills'
case_ wire-inv-before-unchecked $LV 's/before=$(inv) ||/before=$(inv); true ||/' 'RED live-wiring: expect_red() does not fail when the before inventory read fails'
case_ wire-inv-after-unchecked  $LV 's/after=$(inv) ||/after=$(inv); true ||/' 'RED live-wiring: expect_red() does not fail when the after inventory read fails'
case_ wire-inv-swallows-failure $LV 's/ || return 1$//' 'RED live-wiring: inv() must fail when a list read fails or comes back empty'
# inv(): each of its three guards on its own (the queue read, the exchange read, the non-empty test); removing any ONE must be red
case_ wire-inv-queue-read-unchecked    $LV '/^  q=\$(rc list_queues/s/ || return 1$//' 'RED live-wiring: inv() must fail when a list read fails or comes back empty: the queue listing'
case_ wire-inv-exchange-read-unchecked $LV '/^  e=\$(rc list_exchanges/s/ || return 1$//' 'RED live-wiring: inv() must fail when a list read fails or comes back empty: the exchange listing'
case_ wire-inv-nonempty-unchecked      $LV '/^  \[ -n "\$q" \]/s/ || return 1$//' 'RED live-wiring: inv() must fail when a list read fails or comes back empty: the non-empty test'
# heredocs in the live script: a body is not shell text (an apostrophe, a `}` or a drill-looking line in it neither trips nor satisfies a rule);
# `<<<` and `$(( 1 << X ))` are not heredocs and must not swallow the lines after them
TAB=$'\t'; DRL='  drill "overflow: publishes beyond max-length are NACKED (reject-publish) and the client surfaces it" d_nack'
green_ ctl-heredoc-apostrophe   $LV "@sub:inv() {=>inv() {${NL}  cat <<EOT >/dev/null${NL}it's a body${NL}EOT"
green_ ctl-heredoc-brace        $LV "@sub:inv() {=>inv() {${NL}  cat <<'EOT' >/dev/null${NL}}${NL}EOT"
green_ ctl-heredoc-dq-delim     $LV "@sub:inv() {=>inv() {${NL}  cat <<\"EOT\" >/dev/null${NL}it's }${NL}EOT"
green_ ctl-heredoc-dash-tabs    $LV "@sub:inv() {=>inv() {${NL}  cat <<-EOT >/dev/null${NL}${TAB}it's }${NL}${TAB}EOT"
green_ ctl-heredoc-drill-line   $LV "@sub:inv() {=>inv() {${NL}  cat <<EOT >/dev/null${NL}${DRL}${NL}EOT"
green_ ctl-here-string          $LV "@sub:inv() {=>inv() {${NL}  cat <<<EOT >/dev/null${NL}  : 'a'"
green_ ctl-arith-shift          $LV "@sub:inv() {=>inv() {${NL}  : \$(( 1 << EOT ))"
case_ wire-drill-only-in-heredoc $LV "@sub:${DRL}=>  cat <<EOT >/dev/null${NL}${DRL}${NL}EOT" 'RED live-wiring: part_drills() does not run the drill d_nack'
# a probe that does not parse is ONE finding naming the file, and no code path prints a traceback for an unreadable file
one_() { # one_ <name> <file> <append text | @bytes> <expected text> [many]: exactly one RED line (or, with `many`, the rules that read the file may follow), it names the file, no traceback
  local name=$1 file=$2 op=$3 want=$4 many=${5:-} d o n ln
  par_ "$@" || return 0
  k=$((k+1)); d=$tmp/c$k; mkdir -p "$d"; cp -R "$tmp/ctl/." "$d/"
  case $op in
    @bytes) printf '\xff\xfe\n' > "$d/$file";;
    @rm) rm -f "$d/$file";;
    @unread) chmod 000 "$d/$file"; if [ -r "$d/$file" ]; then skipped=$((skipped+1)); echo "note  $name: skipped (this user reads a mode-000 file)"; return; fi;;
    @sub:*) c=$(<"$d/$file"); o=${op#@sub:}; nw=${o#*=>}; o=${o%%=>*}; sub1_ "$c" "$o" "$nw"; printf '%s\n' "$REPLY" > "$d/$file"
      if cmp -s "$d/$file" "$tmp/ctl/$file"; then no "$name: mutation changed nothing"; return; fi;;
    *) printf '%s\n' "$op" >> "$d/$file";;
  esac
  o=$(bash "$check" ${MANI:+"$MANI"} "$d" 2>&1); n=0; while IFS= read -r ln; do [[ $ln == RED* ]] && n=$((n+1)); done <<< "$o"
  if { [ "$n" = 1 ] || [ -n "$many" ]; } && [[ $o == *"$want"* ]] && [[ $o != *Traceback* ]]; then ok "$name: names the file, no traceback"; else no "$name: $n RED, wanted one with '$want': $(echo "$o" | head -n 3 | tr '\n' '|')"; fi
}
one_ probe-syntax-error  $PR 'def (:' 'scripts/amqp_probe.py does not parse'
one_ probe-not-utf8      $PR @bytes 'scripts/amqp_probe.py is not UTF-8 text'
one_ readme-not-utf8     $RD @bytes 'rabbitmq/README.md is not UTF-8 text' many
# an unterminated heredoc is ONE finding naming its delimiter and its opening line, at the end of the file and early in it, and the findings that
# depend on the lost text are not emitted
LVN=$(wc -l < "$tmp/ctl/$LV"); INVN=$(awk '/^inv\(\) \{/{print NR; exit}' "$tmp/ctl/$LV")
one_ heredoc-unterminated-end   $LV 'cat <<EOT' "unterminated heredoc EOT opened at line $((LVN+1))"
one_ heredoc-unterminated-early $LV "@sub:inv() {=>inv() {${NL}  cat <<EOT >/dev/null" "unterminated heredoc EOT opened at line $((INVN+1))"
# an opener on a line that already holds `$((` is still an opener once the arithmetic closed; a pure shift is not one
green_ ctl-heredoc-after-arith  $LV "@sub:inv() {=>inv() {${NL}  x=\$((1<<2)); cat <<EOT >/dev/null${NL}it's }${NL}EOT"
green_ ctl-heredoc-after-arith2 $LV "@sub:inv() {=>inv() {${NL}  : \$(( 1 << 2 )) && cat <<-EOT >/dev/null${NL}${TAB}it's }${NL}${TAB}EOT"
green_ ctl-arith-shift-only     $LV "@sub:inv() {=>inv() {${NL}  x=\$((1<<2)); : 'a'"
# a SyntaxWarning of the probe (an invalid escape becomes an error in a later Python) is one finding with its line
PRN=$(wc -l < "$tmp/ctl/$PR")
one_ probe-invalid-escape $PR 'X = "\d"' "scripts/amqp_probe.py:$((PRN+1)): "
green_ ctl-probe-raw-string $PR '@append:X = r"\d"'
# inv(): judged by what it DOES (a failed read, a failed read with output, an empty read), not by how it is spelled
IQ='  q=$(rc list_queues -p app name 2>/dev/null) || return 1'; IE='  e=$(rc list_exchanges -p app name 2>/dev/null) || return 1'; IN='  [ -n "$q" ] && [ -n "$e" ] || return 1'
green_ ctl-inv-if-not-queue  $LV "@sub:$IQ=>  if ! q=\$(rc list_queues -p app name 2>/dev/null); then return 1; fi"
green_ ctl-inv-if-not-exch   $LV "@sub:$IE=>  if ! e=\$(rc list_exchanges -p app name 2>/dev/null); then return 3; fi"
green_ ctl-inv-brace-nonempty $LV "@sub:$IN=>  { [ -n \"\$q\" ] && [ -n \"\$e\" ]; } || return 1"
green_ ctl-inv-dbracket-nonempty $LV "@sub:$IN=>  [[ -n \$q && -n \$e ]] || return 1"
case_ wire-inv-if-not-swallowed $LV "@sub:$IQ=>  if ! q=\$(rc list_queues -p app name 2>/dev/null); then :; fi" 'RED live-wiring: inv() must fail when a list read fails or comes back empty: the queue listing'
case_ wire-inv-dbracket-unchecked $LV "@sub:$IN=>  [[ -n \$q && -n \$e ]]" 'RED live-wiring: inv() must fail when a list read fails or comes back empty: the non-empty test'
case_ wire-inv-only-queue-tested $LV "@sub:$IN=>  [ -n \"\$q\" ] || return 1" 'RED live-wiring: inv() must fail when a list read fails or comes back empty: the non-empty test'
# inv() is EXECUTED by the check (cut from the live script): in a scratch dir, with nothing inherited, and every unexpected command is a finding that names it
one_ inv-runs-docker      $LV "@sub:inv() {=>inv() {${NL}  docker version >/dev/null 2>&1" 'inv() ran `docker`'
one_ inv-runs-touch       $LV "@sub:inv() {=>inv() {${NL}  touch MARKER" 'inv() ran `touch`'
inv_sandbox_() { # inv_sandbox_ <name> <statement>: the body runs <statement>; the check is run from a separate cwd; nothing of it may appear in the copy or in that cwd
  local name=$1 d w out rc c o nw
  reg_ "$name" || return 0
  k=$((k+1)); d=$tmp/c$k; w=$tmp/w$k; mkdir -p "$d" "$w"; cp -R "$tmp/ctl/." "$d/"
  c=$(<"$d/$LV"); o='inv() {'; nw="inv() {${NL}  $2"; sub1_ "$c" "$o" "$nw"; printf '%s\n' "$REPLY" > "$d/$LV"
  out=$(cd "$w" && bash "$check" ${MANI:+"$MANI"} "$d" 2>&1); rc=$?
  if [ -e "$d/MARKER" ] || [ -e "$w/MARKER" ] || [ -e "$d/rabbitmq/MARKER" ] || [ -e "$d/scripts/MARKER" ]; then no "$name: a file written by inv() appeared outside the scratch dir"; return; fi
  if [ "$3" = green ] && [ $rc -eq 0 ]; then ok "$name: green, nothing written outside the scratch dir"
  elif [ "$3" = red ] && [ $rc -ne 0 ] && [[ $out == *"$4"* ]]; then ok "$name: RED ($4), nothing written outside the scratch dir"
  else no "$name: rc=$rc: $(echo "$out" | head -n 3 | tr '\n' '|')"; fi
}
inv_sandbox_ inv-redirect-stays-in-scratch ': > MARKER' green
inv_sandbox_ inv-touch-cannot-write 'touch MARKER' red 'inv() ran `touch`'
inv_sandbox_ inv-absolute-write-is-a-command-not-found 'cp /dev/null MARKER' red 'inv() ran `cp`'
# a body that never returns: a timeout finding (the selftest shortens the limit), and its background child is killed with its group
PIDF=$tmp/hang.pid; export RABBITMQ_CHECK_INV_TIMEOUT_S=2
one_ inv-hangs $LV "@sub:inv() {=>inv() {${NL}  (while :; do :; done) & echo \$! > $PIDF; wait" 'inv() timed out after 2s'
unset RABBITMQ_CHECK_INV_TIMEOUT_S
flush_
if reg_ "inv-hangs: the spawned group was killed, no child left"; then
  if [ ! -s "$PIDF" ]; then # selected without the one_ case above: make the same run, silently, to leave the pid file
    d=$tmp/hang; mkdir -p "$d"; cp -R "$tmp/ctl/." "$d/"; c=$(<"$d/$LV"); hang_rep="inv() {${NL}  (while :; do :; done) & echo \$! > $PIDF; wait"; sub1_ "$c" "inv() {" "$hang_rep"; printf '%s\n' "$REPLY" > "$d/$LV"
    RABBITMQ_CHECK_INV_TIMEOUT_S=2 bash "$check" ${MANI:+"$MANI"} "$d" >/dev/null 2>&1
  fi
  if [ -s "$PIDF" ] && ! live_ "$(<"$PIDF")"; then ok "inv-hangs: the spawned group was killed, no child left"; else no "inv-hangs: pid file missing or the child is still alive"; fi
fi
# a malformed timeout setting (not a number, inf, nan, zero, negative, over 600) falls back to 20 s: the check behaves as with the default, no traceback
flush_
for bad in abc inf nan 0 -3 601; do
  reg_ "inv timeout setting '$bad': falls back, check green, no traceback" || continue
  o=$(RABBITMQ_CHECK_INV_TIMEOUT_S=$bad bash "$check" ${MANI:+"$MANI"} "$tmp/ctl" 2>&1); rc=$?
  if [ $rc -eq 0 ] && [[ $o != *Traceback* ]] && [[ $o != *crash* ]]; then ok "inv timeout setting '$bad': falls back, check green, no traceback"; else no "inv timeout setting '$bad': rc=$rc $(echo "$o" | head -n 2 | tr '\n' '|')"; fi
done
# both function spellings, a brace in a string and in a comment, and a one-guard-removed body whose two runs share a label: one finding
green_ ctl-inv-function-keyword  $LV "@sub:inv() {=>function inv {"
green_ ctl-inv-function-keyword-parens $LV "@sub:inv() {=>function inv() {"
green_ ctl-inv-brace-in-string   $LV "@sub:inv() {=>inv() {${NL}  : '{'"
green_ ctl-inv-brace-in-comment  $LV "@sub:inv() {=>inv() {${NL}  # } is only a comment"
one_ inv-nonempty-removed-one-finding $LV "@sub:$IN=>  :" 'the non-empty test is not guarded'
# a missing or unreadable file is ONE finding naming it; the rules that read it are not run
one_ gone-probe  $PR @rm 'missing script scripts/amqp_probe.py'
one_ gone-live   $LV @rm 'missing script scripts/rabbitmq-live.sh'
one_ gone-readme $RD @rm 'missing file rabbitmq/README.md'
one_ unread-probe  $PR @unread 'scripts/amqp_probe.py cannot be read'
one_ unread-live   $LV @unread 'scripts/rabbitmq-live.sh cannot be read'
one_ unread-readme $RD @unread 'rabbitmq/README.md cannot be read'
one_ live-not-utf8 $LV @bytes 'scripts/rabbitmq-live.sh is not UTF-8 text'
# alert-rule cases in BLOCK style read like the one-line flow ones (and like the other modules' alert_cases)
bi() { printf '      - eval_time: 4m\n        alertname: RabbitDown\n%s' "$1"; }
U='RabbitDown: 1 promtool case(s) with no exp_alerts value'
case_ alert-block-undecl-omitted $RT "@sub:$RQ=>$RQ${NL}$(bi '')" "$U"
case_ alert-block-undecl-bare    $RT "@sub:$RQ=>$RQ${NL}$(bi '        exp_alerts:')" "$U"
case_ alert-block-undecl-bare-c  $RT "@sub:$RQ=>$RQ${NL}$(bi '        exp_alerts: # c')" "$U"
case_ alert-block-undecl-null    $RT "@sub:$RQ=>$RQ${NL}$(bi '        exp_alerts: null')" "$U"
case_ alert-block-undecl-tilde   $RT "@sub:$RQ=>$RQ${NL}$(bi '        exp_alerts: ~')" "$U"
green_ ctl-alert-block-quiet         $RT "@sub:$RQ=>$RQ${NL}$(bi '        exp_alerts: []')"
green_ ctl-alert-block-quiet-space   $RT "@sub:$RQ=>$RQ${NL}$(bi '        exp_alerts: [ ]')"
green_ ctl-alert-block-quiet-comment $RT "@sub:$RQ=>$RQ${NL}$(bi '        exp_alerts: []  # c')"
green_ ctl-alert-block-fire-flow     $RT "@sub:$RQ=>$RQ${NL}$(bi '        exp_alerts: [{exp_labels: {severity: page}}]')"
green_ ctl-alert-block-fire-block    $RT "@sub:$RQ=>$RQ${NL}$(bi "        exp_alerts:${NL}          - exp_labels: {severity: page}")"
green_ ctl-alert-block-fire-comment  $RT "@sub:$RQ=>$RQ${NL}$(bi "        exp_alerts: # c${NL}          - exp_labels: {severity: page}")"
# non-vacuity of the block reader: with the flow cases of RabbitDown renamed away, a block firing case + a block quiet case satisfy the rule
# (green), and the block quiet case ALONE leaves it with no FIRING case (red)
BQ="      - eval_time: 4m\\${NL}        alertname: RabbitDown\\${NL}        exp_alerts: []"
BF="      - eval_time: 4m\\${NL}        alertname: RabbitDown\\${NL}        exp_alerts: # c\\${NL}          - exp_labels: {severity: page}"
RN='s/alertname: RabbitDown,/alertname: Other,/g'
# intended contract change: the control renames RabbitDown's flow cases to Other, which has NO rule; a firing entry for an alert with no rule is now its own
# finding (exp_alerts names an alert with no rule), so the control asserts that finding instead of green
case_ ctl-alert-block-only-cases $RT "$RN;/alertname: Other, exp_alerts: \[\]}\$/a\\${NL}$BQ\\${NL}$BF" 'RED alert-tested: exp_alerts names an alert with no rule: Other'
# a FIRING exp_alerts entry must carry the rule's severity in exp_labels (RabbitDown's rule says page): wrong, omitted, null and ~ are each one finding
SV='does not carry the rule'"'"'s severity in exp_labels'
case_ alert-sev-wrong    $RT "@sub:$RQ=>$RQ${NL}$(bi "        exp_alerts:${NL}          - exp_labels: {severity: ticket}")" "$SV"
case_ alert-sev-omitted  $RT "@sub:$RQ=>$RQ${NL}$(bi "        exp_alerts:${NL}          - exp_labels: {job: rabbitmq}")" "$SV"
case_ alert-sev-null     $RT "@sub:$RQ=>$RQ${NL}$(bi "        exp_alerts:${NL}          - exp_labels: null")" "$SV"
case_ alert-sev-tilde    $RT "@sub:$RQ=>$RQ${NL}$(bi "        exp_alerts:${NL}          - exp_labels: ~")" "$SV"
green_ ctl-alert-sev-order-quoted $RT "@sub:$RQ=>$RQ${NL}$(bi "        exp_alerts:${NL}          - exp_labels: {job: rabbitmq, severity: 'page'}")"
case_ alert-block-only-quiet $RT "$RN;/alertname: Other, exp_alerts: \[\]}\$/a\\${NL}$BQ" 'RED alert-tested: RabbitDown has no FIRING'
# staleness of the server and client pins: 365 days (UTC) is the last green day, 366 the first red one; every date is computed from today
case_ pins-stale-edge-over $LK "$(lockdates 366)" 'RED pins: image.lock verified_utc is 366 days old (limit 365)'
green_ ctl-stale-edge-under $LK "$(lockdates 365)"
# the probe reads max-length by PARSING definitions.json: key order does not matter; a missing policy fails
mlen() { python3 -I -B -c 'import sys;sys.path.insert(0,sys.argv[1])
import amqp_probe as p
try:
    print(p.declared_max_length(sys.argv[2]))
except ValueError as e:
    print("refused:", e)' "$tmp/ctl/scripts" "$1" 2>&1; }
[ -n "$CNT" ] || python3 -I - "$tmp/ctl/rabbitmq/definitions/definitions.json" "$tmp/reordered.json" "$tmp/nopolicy.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for p in d["policies"]:
    p["definition"] = dict(reversed(list(p["definition"].items())))
d["policies"] = list(reversed(d["policies"]))
json.dump(dict(reversed(list(d.items()))), open(sys.argv[2], "w"), indent=1)
d["policies"][0]["name"] = d["policies"][1]["name"] = "other"
json.dump(d, open(sys.argv[3], "w"))
PY
flush_
if reg_ "max-length is parsed from the source definitions: 10000"; then
  [ "$(mlen "$tmp/ctl/rabbitmq/definitions/definitions.json")" = 10000 ] && ok "max-length is parsed from the source definitions: 10000" || no "max-length of the source definitions: $(mlen "$tmp/ctl/rabbitmq/definitions/definitions.json")"
fi
flush_
if reg_ "control: policies, keys and members reordered: still 10000"; then
  [ "$(mlen "$tmp/reordered.json")" = 10000 ] && ok "control: policies, keys and members reordered: still 10000" || no "max-length of the reordered definitions: $(mlen "$tmp/reordered.json")"
fi
flush_
if reg_ "no orders-work policy: refused"; then
  out=$(mlen "$tmp/nopolicy.json"); case "$out" in *"no single orders-work policy"*) ok "no orders-work policy: refused";; *) no "no policy was accepted: $out";; esac
fi

# the rendered definitions: render, then `fresh` accepts the render and refuses a hand-edited one
gen=$tmp/ctl/scripts/rabbitmq_defs.py; rd=$tmp/rendered
rrc=0; [ -n "$CNT" ] || { python3 -I "$gen" render "$tmp/ctl" "$rd" >/dev/null 2>&1; rrc=$?; }   # the fixture the next four cases read
flush_
if reg_ "render: secrets rendered"; then if [ $rrc -eq 0 ]; then ok "render: secrets rendered"; else no "render failed"; fi; fi
flush_
if reg_ "fresh: the render is accepted"; then
  if python3 -I "$gen" fresh "$tmp/ctl" "$rd/definitions.json" >/dev/null 2>&1; then ok "fresh: the render is accepted"; else no "fresh: render refused"; fi
fi
flush_
if reg_ "render replaced every placeholder with a hash"; then
  if grep -Fq '@HASH:' "$rd/definitions.json"; then no "render left a placeholder"; else ok "render replaced every placeholder with a hash"; fi
fi
flush_
if reg_ "render: definitions.json is 0600"; then
  if [ "$(stat -c '%a' "$rd/definitions.json" 2>/dev/null || stat -f '%Lp' "$rd/definitions.json")" = 600 ]; then ok "render: definitions.json is 0600"; else no "render: definitions.json is not 0600"; fi
fi
flush_
if reg_ "fresh: a hand-edited definitions.json is refused"; then
  sed 's/orders\\\\\.ex/orders.x/' "$rd/definitions.json" > "$tmp/stale.json"
  if cmp -s "$tmp/stale.json" "$rd/definitions.json"; then no "fresh: stale mutation changed nothing"
  elif python3 -I "$gen" fresh "$tmp/ctl" "$tmp/stale.json" >/dev/null 2>&1; then no "fresh: a hand-edited definitions.json was accepted"; else ok "fresh: a hand-edited definitions.json is refused"; fi
fi

# SELFTEST_ONLY: a filter that matches nothing FAILS (it names itself); one that matches runs only those cases (nested runs; none of these labels matches
# the nested filters, so they never recurse). SELFTEST_COUNT_ONLY: the hook counts what this run registers, and every selected case reported once.
flush_
if reg_ "selftest-filter: a filter that matches nothing fails"; then
  out=$(SELFTEST_ONLY='^no-such-case-zz$' bash "${BASH_SOURCE[0]}" 2>&1); rc=$?
  if [ $rc -ne 0 ] && [[ $out == *"SELFTEST_ONLY='^no-such-case-zz\$' matched no case"* ]]; then ok "selftest-filter: a filter that matches nothing fails"; else no "selftest-filter: a filter that matches nothing did not fail (rc=$rc)"; fi
fi
flush_
if reg_ "selftest-filter: a filter that matches runs only those cases"; then
  out=$(SELFTEST_ONLY='^inv-hangs' bash "${BASH_SOURCE[0]}" 2>&1); rc=$?
  if [ $rc -eq 0 ] && [[ $out =~ rabbitmq-selftest:\ [1-3]\ ok,\ 0\ failed ]]; then ok "selftest-filter: a filter that matches runs only those cases"; else no "selftest-filter: the matching filter ran something else (rc=$rc): $(echo "$out" | tail -n 2 | tr '\n' '|')"; fi
fi
flush_
if reg_ "selftest-count: the count hook equals this run, every case reported once"; then
  hook=$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')
  if [ "$hook" = "$N" ] && [ $((pass+fail+skipped+1)) = "$S" ]; then ok "selftest-count: the count hook equals this run, every case reported once"
  else no "selftest-count: hook says '$hook', this run registered $N; selected $S, reported $((pass+fail+skipped))"; fi
fi

flush_
[ -z "$CNT" ] || { echo "would run: $N ok"; exit 0; }
if [ -n "${SELFTEST_ONLY:-}" ] && [ "$S" = 0 ]; then echo "rabbitmq-selftest: SELFTEST_ONLY='$SELFTEST_ONLY' matched no case"; exit 1; fi
echo "rabbitmq-selftest: $pass ok, $fail failed, $((SECONDS-t0))s"
[ $fail -eq 0 ]
