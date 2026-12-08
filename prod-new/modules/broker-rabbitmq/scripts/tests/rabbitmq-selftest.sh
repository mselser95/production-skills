#!/usr/bin/env bash
# rabbitmq-selftest.sh - hermetic. Drives scripts/rabbitmq-check.sh over the REAL module files and
# over a mutated copy per rule. Each case: copy the tree, require the check GREEN on the
# unmutated copy (the control), apply ONE mutation, require the file actually changed, then
# require RED with the expected rule text. No docker, no network.
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
check=$here/scripts/rabbitmq-check.sh
if [ -f "$here/module.json" ]; then MANI=--manifest; echo "manifest cases: run"; else MANI=""; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0   # the repo-side guard reads only the announcement above
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pskl-rabbitmq-selftest.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0; k=0
t0=$SECONDS
ok() { pass=$((pass+1)); echo "ok    $1"; }
no() { fail=$((fail+1)); echo "FAIL  $1"; }
NL=$'\n'

out=$(bash "$check" ${MANI:+"$MANI"} "$here" 2>&1); rc=$?
if [ $rc -eq 0 ]; then ok "real module: check is green"; else echo "$out" | tail -n 8; no "real module: check is green"; fi

# ONE control copy, placed like every mutated copy (a sibling directory), checked green once;
# each case then copies the control and changes ONE file.
mkdir -p "$tmp/ctl"; cp -R "$here/." "$tmp/ctl/"
if out=$(bash "$check" ${MANI:+"$MANI"} "$tmp/ctl" 2>&1); then ok "control copy (same placement as the mutants): green"; else echo "$out" | tail -n 5; no "control copy not green"; fi

# case <name> <relative file> <@touch | @rm | @append:<text> | @sub:<old>=><new> | sed script> <expected RED text>
case_() {
  local name=$1 file=$2 op=$3 want=$4 d f c o nw
  k=$((k+1)); d=$tmp/c$k; mkdir -p "$d"; cp -R "$tmp/ctl/." "$d/"
  f=$d/$file
  case $op in
    @touch) [ -e "$f" ] && { no "$name: file already exists"; return; }; mkdir -p "$(dirname "$f")"; : > "$f";;
    @rm) [ -e "$f" ] || { no "$name: nothing to remove"; return; }; rm -f "$f";;
    @sub:*) # replace the first occurrence, literally (no regex, no sed dialect)
      c=$(<"$f"); o=${op#@sub:}; o=${o%%=>*}; nw=${op#*=>}
      printf '%s\n' "${c/"$o"/"$nw"}" > "$f"
      if cmp -s "$f" "$tmp/ctl/$file"; then no "$name: mutation changed nothing"; return; fi;;
    @append:*) printf '%s\n' "${op#@append:}" >> "$f";;
    *) cp "$f" "$f.orig"; sed -e "$op" "$f.orig" > "$f"
       if cmp -s "$f" "$f.orig"; then no "$name: mutation changed nothing"; return; fi
       rm -f "$f.orig";;
  esac
  out=$(bash "$check" ${MANI:+"$MANI"} "$d" 2>&1); rc=$?
  if [ $rc -ne 0 ] && [[ $out == *"$want"* ]]; then ok "$name RED ($want)"
  else no "$name: rc=$rc, wanted '$want', got: $(echo "$out" | head -n 3 | tr '\n' '|')"; fi
}

LK=rabbitmq/image.lock; CP=rabbitmq/compose.yml; CF=rabbitmq/conf/rabbitmq.conf; DF=rabbitmq/definitions/definitions.json
RU=rabbitmq/observability/alerts/rabbitmq.rules.yml; RT=rabbitmq/observability/alerts/rabbitmq.rules.test.yml; RB=rabbitmq/observability/RUNBOOK.md; RD=rabbitmq/README.md
# pins
case_ pins-latest         $LK 's/^server.tag = .*/server.tag = latest/' 'RED pins: server: tag is latest'
case_ pins-no-digest      $LK 's/^server.digest = .*/server.digest = sha256:abc/' 'RED pins: server: digest'
case_ pins-arch-digest    $LK 's/^server.digest.linux\/arm64 = .*/server.digest.linux\/arm64 = sha256:zz/' 'RED pins: server.digest.linux/arm64'
case_ pins-too-young      $LK 's/^server.release_utc = .*/server.release_utc = 2026-12-01/' 'RED pins: server release is'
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
  local name=$1 file=$2 d c o; k=$((k+1)); d=$tmp/c$k; mkdir -p "$d"; cp -R "$tmp/ctl/." "$d/"; c=$(<"$d/$file")
  [[ $c == *"$3"* ]] || { no "$name: anchor not found"; return; }
  printf '%s\n' "${c//"$3"/"$4"}" > "$d/$file"; o=$(bash "$check" ${MANI:+"$MANI"} "$d" 2>&1)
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

# the rendered definitions: render, then `fresh` accepts the render and refuses a hand-edited one
gen=$tmp/ctl/scripts/rabbitmq_defs.py; rd=$tmp/rendered
if python3 -I "$gen" render "$tmp/ctl" "$rd" >/dev/null 2>&1; then ok "render: secrets rendered"; else no "render failed"; fi
if python3 -I "$gen" fresh "$tmp/ctl" "$rd/definitions.json" >/dev/null 2>&1; then ok "fresh: the render is accepted"; else no "fresh: render refused"; fi
if grep -Fq '@HASH:' "$rd/definitions.json"; then no "render left a placeholder"; else ok "render replaced every placeholder with a hash"; fi
if [ "$(stat -c '%a' "$rd/definitions.json" 2>/dev/null || stat -f '%Lp' "$rd/definitions.json")" = 600 ]; then ok "render: definitions.json is 0600"; else no "render: definitions.json is not 0600"; fi
sed 's/orders\\\\\.ex/orders.x/' "$rd/definitions.json" > "$tmp/stale.json"
if cmp -s "$tmp/stale.json" "$rd/definitions.json"; then no "fresh: stale mutation changed nothing"
elif python3 -I "$gen" fresh "$tmp/ctl" "$tmp/stale.json" >/dev/null 2>&1; then no "fresh: a hand-edited definitions.json was accepted"; else ok "fresh: a hand-edited definitions.json is refused"; fi

echo "rabbitmq-selftest: $pass ok, $fail failed, $((SECONDS-t0))s"
[ $fail -eq 0 ]
