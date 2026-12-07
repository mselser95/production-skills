#!/usr/bin/env bash
# kafka-check-selftest.sh - one mutation per rule against the REAL module files, RED with a green control.
#  - bash rules (scripts/kafka-check.sh, run with --skip-conf): ONE shared tree, swap one file, run, restore, final control.
#  - python rules (kafka_conf.py: conf, compose, entrypoint, mounts; kafka_topics.py: topics, drift): scripts/tests/kafka_selftest.py,
#    ONE process, a control before every mutant.
# Hermetic, no docker, no network. Needs bash >= 4, python3 + PyYAML (the CI image has both).
# TESTS: candidate (pinning: false); TTL 2027-06-30; guards the module's static invariants.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/kafka-selftest.XXXXXX")" || exit 2
[[ $work == */kafka-selftest.* ]] || exit 2
trap 'rm -rf -- "$work"' EXIT
t="$work/t"; mkdir -p "$t/scripts"; cp -R "$root/kafka" "$t/kafka"; cp "$root"/scripts/kafka-up.sh "$root"/scripts/kafka-py.sh "$root"/scripts/kafka_topics.py "$root"/scripts/kafka-live.sh "$t/scripts/"
rm -rf "$t/kafka/tls" "$t/kafka/observability/jmx/"*.jar
find "$t/kafka/secrets" -type f ! -name '.gitignore' ! -name '*.example' -delete
pass=0; fail=0; NL=$'\n'
chk() { bash "$root/scripts/kafka-check.sh" "$t" "$@" 2>&1; }
ctl="$(chk)"; grep -q 'kafka-check: ok' <<<"$ctl" || { echo "RED-CONTROL: full check not green on the shared tree: ${ctl:0:300}"; exit 1; }

mut() { # mut <rule> <relfile> <from> <to>   (from empty = create the file)
  local rule="$1" f="$t/kafka/$2" out
  if [[ -z $3 ]]; then printf '%s' "$4" >"$f"
  else
    cp "$f" "$work/orig"; local c; c="$(<"$f")"
    [[ $c == *"$3"* ]] || { echo "  vacuous: '$3' not in $2"; fail=$((fail + 1)); return; }
    printf '%s\n' "${c/"$3"/"$4"}" >"$f"
  fi
  out="$(chk --skip-conf)"
  if [[ -z $3 ]]; then rm -f "$f"; else cp "$work/orig" "$f"; fi
  if grep -q "^FAIL $rule:" <<<"$out"; then echo "RED   $rule  ($2: ${3:0:40})"; pass=$((pass + 1)); else echo "NOT-RED $rule ($2): ${out:0:200}"; fail=$((fail + 1)); fi
}
keep() { # keep <relfile> <from> <to>: a LEGITIMATE edit; the check must stay green (guards the rule against false reds)
  local f="$t/kafka/$1" out c; cp "$f" "$work/orig"; c="$(<"$f")"
  [[ $c == *"$2"* ]] || { echo "  vacuous: '$2' not in $1"; fail=$((fail + 1)); return; }
  printf '%s\n' "${c/"$2"/"$3"}" >"$f"; out="$(chk --skip-conf)"; cp "$work/orig" "$f"
  if grep -q 'kafka-check: ok' <<<"$out"; then echo "GREEN ok-edit ($1: ${2:0:40})"; pass=$((pass + 1)); else echo "FALSE-RED ($1): ${out:0:200}"; fail=$((fail + 1)); fi
}
mut PIN-LOCK image.lock 'kafka.digest = sha256:833b' 'kafka.digest = sha256:83'
mut PIN-COMPOSE compose.yml '4.4.0@sha256:833b867a' '4.4.0@sha256:933b867a'
mut PIN-COMPOSE compose.observability.yml 'v1.11.0@sha256:54d4296c5b8ce01232f6762e06cbc3eec25887c0b5c5940ccb9e891ac7fc51d8' 'latest'
mut CONF-ACL conf/server.dev.properties 'allow.everyone.if.no.acl.found=false' 'allow.everyone.if.no.acl.found=true'
mut CONF-ACL conf/server.controller.properties 'authorizer.class.name=org.apache.kafka.metadata.authorizer.StandardAuthorizer' 'authorizer.class.name='
mut CONF-TOPICS conf/server.dev.properties 'auto.create.topics.enable=false' 'auto.create.topics.enable=true'
mut CONF-TOPICS conf/server.broker.properties 'unclean.leader.election.enable=false' 'unclean.leader.election.enable=true'
mut CONF-PLAIN conf/server.dev.properties 'CLIENT:SASL_SSL' 'CLIENT:SASL_PLAINTEXT'
mut CONF-TLS conf/server.controller.properties 'ssl.enabled.protocols=TLSv1.3,TLSv1.2' 'ssl.enabled.protocols=TLSv1.3,TLSv1.2,TLSv1.1'
mut CONF-SUPER conf/server.dev.properties 'super.users=User:admin;User:CN=kafka' 'super.users=User:*'
mut CONF-SECRET conf/server.dev.properties 'ssl.keystore.password=${directory:/run/secrets:kafka_tls_password}' 'ssl.keystore.password=changeit'
mut CONF-DUP conf/server.dev.properties 'num.partitions=1' "num.partitions=1${NL}num.partitions=9"
mut CONF-ROLES conf/server.broker.properties 'process.roles=broker' 'process.roles=broker,controller'
mut CONF-PROD-RF conf/server.broker.properties 'min.insync.replicas=2' 'min.insync.replicas=1'
mut ENV compose.yml 'LOG_DIR: /tmp/logs' "LOG_DIR: /tmp/logs${NL}      KAFKA_CONF: /tmp/other.properties"
mut ENV bootstrap/entrypoint.sh 'conf=/etc/kafka/conf/server.dev.properties' 'conf="${KAFKA_CONF:-/etc/kafka/conf/server.dev.properties}"'
mut HARDEN compose.yml 'cap_drop: [ALL]' 'cap_drop: []'
mut HARDEN compose.yml 'read_only: true' 'read_only: false'
mut HARDEN compose.yml 'healthcheck:' 'hcheck:'
mut PORTS compose.yml '"127.0.0.1:9092:9092"' '"9092:9092"'
mut SECRET compose.yml 'LOG_DIR: /tmp/logs' "LOG_DIR: /tmp/logs${NL}      DB_PASSWORD: hunter2"
mut GITIGNORE .gitignore "${NL}tls/" ''
mut TLS-INIT bootstrap/init.sh 'rsa:3072' 'rsa:1024'
mut TLS-INIT bootstrap/init.sh 'umask 077' 'umask 022'
mut PARITY observability/required-metrics.txt 'jmx kafka_server_isr_expands_total' "jmx kafka_fake_metric${NL}jmx kafka_server_isr_expands_total"
mut PARITY observability/required-metrics.txt 'exporter kafka_consumergroup_lag' ''
mut PARITY observability/jmx/jmx-exporter.yml 'name: kafka_server_under_replicated_partitions' 'name: kafka_server_underrepl'
mut ALERT-METRIC observability/alerts/kafka.rules.yml 'kafka_controller_offline_partitions) > 0' 'kafka_controller_offline_partitionz) > 0'
mut ALERT-RUNBOOK observability/RUNBOOK.md '## KafkaBrokerDown' '## KafkaBrokerDwn'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.yml 'RUNBOOK.md#KafkaBrokerDown' 'RUNBOOK.md#KafkaBrokerDwn'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.yml "runbook_url: \"RUNBOOK.md#KafkaBrokerDown\"${NL}      - alert: KafkaExporterDown" "${NL}      - alert: KafkaExporterDown${NL}        annotations:${NL}          runbook_url: \"RUNBOOK.md#KafkaBrokerDown\""
mut ALERT-RUNBOOK observability/alerts/kafka.rules.yml 'runbook_url: "RUNBOOK.md#KafkaBrokerDown"' '# runbook_url: "RUNBOOK.md#KafkaBrokerDown"'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.yml 'runbook_url: "RUNBOOK.md#KafkaBrokerDown"' 'runbook_url: "RUNBOOK.md#KafkaExporterDown"'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.yml 'runbook_url: "RUNBOOK.md#KafkaBrokerDown"' "runbook_url: \"RUNBOOK.md#KafkaBrokerDown\"${NL}          runbook_url: \"RUNBOOK.md#KafkaBrokerDown\""
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml 'runbook_url: "RUNBOOK.md#KafkaBrokerDown"' 'runbook_url: "RUNBOOK.md#KafkaExporterDown"'
# a runbook_url inside a `description: |` block scalar is text, not the key (the real key replaced by it)
mut ALERT-RUNBOOK observability/alerts/kafka.rules.yml 'runbook_url: "RUNBOOK.md#KafkaBrokerDown"' "description: |${NL}            runbook_url: \"RUNBOOK.md#KafkaBrokerDown\""
# a firing case for an alert the rules file does not define
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml '        exp_alerts: []' "        exp_alerts: []${NL}      - eval_time: 1m${NL}        alertname: GhostAlert${NL}        exp_alerts:${NL}          - exp_labels: {severity: warning}${NL}            exp_annotations:${NL}              runbook_url: \"RUNBOOK.md#GhostAlert\""
# a second exp_alerts entry (another label set) WITHOUT the link is red; with it the case stays green
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml 'runbook_url: "RUNBOOK.md#KafkaOfflinePartitions"' "runbook_url: \"RUNBOOK.md#KafkaOfflinePartitions\"${NL}          - exp_labels: {severity: critical, p: b}${NL}            exp_annotations:${NL}              summary: x"
keep observability/alerts/kafka.rules.test.yml 'runbook_url: "RUNBOOK.md#KafkaOfflinePartitions"' "runbook_url: \"RUNBOOK.md#KafkaOfflinePartitions\"${NL}          - exp_labels: {severity: critical, p: b}${NL}            exp_annotations:${NL}              runbook_url: \"RUNBOOK.md#KafkaOfflinePartitions\""
# the same in the test file: a runbook_url inside a `description: |` scalar under exp_annotations is text, not the key
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml 'runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"' "description: |${NL}                runbook_url: \"RUNBOOK.md#KafkaUnderReplicatedPartitions\""
mut EXPORTER-LP compose.observability.yml '--sasl.username=exporter' '--sasl.username=admin'
mut CI-WIRED Makefile 'test rules' 'tst rules'
mut CI-WIRED Makefile 'check-fast:' "check-fast:${NL}	bash ../scripts/kafka-check.sh .. --skip-conf"
mut COMPOSE-F compose.override.yml '' 'services: {kafka: {environment: {X: y}}}'
mut COMPOSE-F Makefile 'config -q' '-f evil.yml config -q'
ctl="$(chk)"; grep -q 'kafka-check: ok' <<<"$ctl" || { echo "RED-CONTROL: shared tree not restored exactly: ${ctl:0:200}"; fail=$((fail + 1)); }
py="$(python3 -I -B "$here/kafka_selftest.py" "$root" "$t" 2>&1)"; echo "$py" | grep -vE '^kafka_selftest'
pp="$(grep -c '^RED   ' <<<"$py")"; pass=$((pass + pp)); grep -q '^kafka_selftest.py: .* 0 failed' <<<"$py" || fail=$((fail + 1))
echo "kafka-check-selftest: $pass ok (RED with green controls), $fail failed"
((fail == 0))
