#!/usr/bin/env bash
# kafka-check-selftest.sh - one mutation per rule against the REAL module files, RED with a green control.
#  - bash rules (scripts/kafka-check.sh, run with --skip-conf): ONE shared tree, swap one file, run, restore, final control.
#  - python rules (kafka_conf.py: conf, compose, entrypoint, mounts; kafka_topics.py: topics, drift): scripts/tests/kafka_selftest.py,
#    ONE process, a control before every mutant.
# Hermetic, no docker, no network. Runs under bash 3.2 (macOS /bin/bash) and newer; needs python3 + PyYAML (the CI image has both).
# TESTS: candidate (pinning: false); TTL 2027-06-30; guards the module's static invariants.
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
work="$(mktemp -d "$(_t=${TMPDIR:-/tmp}; echo "${_t%/}")/kafka-selftest.XXXXXX")" || exit 2
[[ $work == */kafka-selftest.* ]] || exit 2
trap 'rm -rf -- "$work"' EXIT
t="$work/t"; mkdir -p "$t/scripts"; cp -R "$root/kafka" "$t/kafka"; cp "$root"/scripts/kafka-up.sh "$root"/scripts/kafka-py.sh "$root"/scripts/kafka_topics.py "$root"/scripts/kafka-live.sh "$t/scripts/"
rm -rf "$t/kafka/tls" "$t/kafka/observability/jmx/"*.jar
find "$t/kafka/secrets" -type f ! -name '.gitignore' ! -name '*.example' -delete
pass=0; fail=0; NL=$'\n'
# SELFTEST_ONLY=<regex> runs only the cases whose printed label matches ("<RULE>  (<file>: <from>)", "ok-edit (...)", "<RULE|ok>  (<label>)", "ONCE <regex>",
# "ONE <label>", "topics:..."; the python half reads the same variable), and FAILS when it matches none; an unselected case does none of its work.
# SELFTEST_COUNT_ONLY=1 prints `would run: N ok` (N = every case the full run reports, the filter ignored) and exits 0 before any case executes.
# Every case registers (reg_ here, want() in kafka_selftest.py) and reports exactly once; the last case checks that, and the hook against this run.
CNT=${SELFTEST_COUNT_ONLY:-}; N=0; S=0
sel() { [[ -z ${SELFTEST_ONLY:-} || $1 =~ $SELFTEST_ONLY ]]; }
reg_() { N=$((N + 1)); [[ -z $CNT ]] || return 1; sel "$1" || return 1; S=$((S + 1)); }
chk() { bash "$root/scripts/kafka-check.sh" "$t" "$@" 2>&1; }
if [[ -z $CNT ]]; then ctl="$(chk)"; grep -q 'kafka-check: ok' <<<"$ctl" || { echo "RED-CONTROL: full check not green on the shared tree: ${ctl:0:300}"; exit 1; }; fi

# sub1_ <text> <old> <new>: REPLY = text with the first literal old replaced (unchanged when old is empty or absent). bash 3.2's ${t/"old"/new} costs ~13 s on a 19 KB text under a UTF-8 locale; prefix/suffix cuts do not.
sub1_() { if [ -n "$2" ] && case $1 in *"$2"*) true;; *) false;; esac; then REPLY=${1%%"$2"*}$3${1#*"$2"}; else REPLY=$1; fi; }
mut() { # mut <rule> <relfile> <from> <to>   (from empty = create the file)
  local rule="$1" f="$t/kafka/$2" out
  reg_ "$rule  ($2: ${3:0:40})" || return 0
  if [[ -z $3 ]]; then printf '%s' "$4" >"$f"
  else
    cp "$f" "$work/orig"; local c; c="$(<"$f")"
    [[ $c == *"$3"* ]] || { echo "  vacuous: '$3' not in $2"; fail=$((fail + 1)); return; }
    sub1_ "$c" "$3" "$4"; printf '%s\n' "$REPLY" >"$f"
  fi
  out="$(chk --skip-conf)"
  if [[ -z $3 ]]; then rm -f "$f"; else cp "$work/orig" "$f"; fi
  if grep -q "^FAIL $rule:" <<<"$out"; then echo "RED   $rule  ($2: ${3:0:40})"; pass=$((pass + 1)); else echo "NOT-RED $rule ($2): ${out:0:200}"; fail=$((fail + 1)); fi
  grep -q "^FAIL $rule:" <<<"$out" && echo "MUTATION-RED: $rule/$2"
}
keep() { # keep <relfile> <from> <to>: a LEGITIMATE edit; the check must stay green (guards the rule against false reds)
  local f="$t/kafka/$1" out c; reg_ "ok-edit ($1: ${2:0:40})" || return 0; cp "$f" "$work/orig"; c="$(<"$f")"
  [[ $c == *"$2"* ]] || { echo "  vacuous: '$2' not in $1"; fail=$((fail + 1)); return; }
  sub1_ "$c" "$2" "$3"; printf '%s\n' "$REPLY" >"$f"; out="$(chk --skip-conf)"; cp "$work/orig" "$f"
  if grep -q 'kafka-check: ok' <<<"$out"; then echo "GREEN ok-edit ($1: ${2:0:40})"; pass=$((pass + 1)); else echo "FALSE-RED ($1): ${out:0:200}"; fail=$((fail + 1)); fi
}
bkn=()   # files saved by two(): name i is kept at $work/bk.i (parallel to an associative array, which bash 3.2 lacks)
bkhas_() { local i; for ((i = 0; i < ${#bkn[@]}; i++)); do [[ ${bkn[i]} == "$1" ]] && return 0; done; return 1; }
two() { # two <ok|RULE> <label> then (<relfile> <from> <to>)...: several edits, applied in order, restored after; ok = the check stays green, RULE = it must report that rule
  local want="$1" label="$2" out c f i; shift 2; local -a fl=()
  reg_ "$want  ($label)" || return 0
  while (($#)); do f="$t/kafka/$1"; bkhas_ "$1" || { cp "$f" "$work/bk.${#bkn[@]}"; bkn+=("$1"); }; fl+=("$1")
    c="$(<"$f")"; [[ $c == *"$2"* ]] || { echo "  vacuous: '${2:0:40}' not in $1"; fail=$((fail + 1)); shift 3; continue; }
    sub1_ "$c" "$2" "$3"; printf '%s\n' "$REPLY" >"$f"; shift 3; done
  out="$(chk --skip-conf)"; for ((i = 0; i < ${#bkn[@]}; i++)); do cp "$work/bk.$i" "$t/kafka/${bkn[i]}"; done; bkn=()
  if [[ $want == ok ]]; then
    if grep -q 'kafka-check: ok' <<<"$out"; then echo "GREEN $label"; pass=$((pass + 1)); else echo "FALSE-RED ($label): ${out:0:200}"; fail=$((fail + 1)); fi
  elif grep -q "^FAIL $want:" <<<"$out"; then echo "RED   $want  ($label)"; pass=$((pass + 1)); else echo "NOT-RED $want ($label): ${out:0:200}"; fail=$((fail + 1)); fi
  [[ $want != ok ]] && grep -q "^FAIL $want:" <<<"$out" && echo "MUTATION-RED: $want/$label"
}
once() { # once <relfile> <from> <to> <regex>: after the edit exactly ONE finding line matches <regex> (one finding per alert, not per case)
  local f="$t/kafka/$1" out c n; reg_ "ONCE $4" || return 0; cp "$f" "$work/orig"; c="$(<"$f")"; [[ $c == *"$2"* ]] || { echo "  vacuous: '${2:0:40}' not in $1"; fail=$((fail + 1)); return; }
  sub1_ "$c" "$2" "$3"; printf '%s\n' "$REPLY" >"$f"; out="$(chk --skip-conf)"; cp "$work/orig" "$f"
  n="$(grep -c "$4" <<<"$out")"; if [[ $n == 1 ]]; then echo "ONCE  $4"; pass=$((pass + 1)); else echo "NOT-ONCE ($n lines for $4)"; fail=$((fail + 1)); fi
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
mut NO-ARGV-PW compose.observability.yml "- '@/run/secrets/exporter_args'" '- --sasl.password=x'
mut NO-ARGV-PW compose.observability.yml "- '@/run/secrets/exporter_args'" "- '@/run/secrets/exporter_args'${NL}      - --sasl.password=x"
mut NO-ARGV-PW ../scripts/kafka-up.sh 'set -euo pipefail' "set -euo pipefail${NL}export KAFKA_EXPORTER_PASSWORD=x"
mut NO-ARGV-PW ../scripts/kafka-live.sh '--add-config-file /tmp/add-$u.properties' "--add-config 'SCRAM-SHA-512=[password=\${PW[\$u]}]'"
mut CI-WIRED Makefile 'test rules' 'tst rules'
mut VERIFY-LIVE Makefile 'verify: check-fast test' 'verify: check-fast test live'
mut VERIFY-LIVE Makefile 'verify: check-fast test' "verify: check-fast test${NL}	bash \$(ROOT)/scripts/kafka-live.sh"
mut VERIFY-LIVE Makefile 'live:' 'livex:'
mut CI-WIRED Makefile 'check-fast:' "check-fast:${NL}	bash ../scripts/kafka-check.sh .. --skip-conf"
mut COMPOSE-F compose.override.yml '' 'services: {kafka: {environment: {X: y}}}'
mut COMPOSE-F Makefile 'config -q' '-f evil.yml config -q'
# ---- B33: structure, not text. Each mutation is paired with an honest variant that must stay green.
# RUNBOOK heading as text: in a code fence, in an HTML comment (RED); a trailing-space heading is still a heading (GREEN)
mut ALERT-RUNBOOK observability/RUNBOOK.md '## KafkaBrokerDown' "${NL}\`\`\`${NL}## KafkaBrokerDown${NL}\`\`\`"
mut ALERT-RUNBOOK observability/RUNBOOK.md '## KafkaBrokerDown' "<!--${NL}## KafkaBrokerDown${NL}-->"
keep observability/RUNBOOK.md '## KafkaBrokerDown' '## KafkaBrokerDown  '
# a block scalar introduced with an anchor or a tag still hides its body, in the rules and in the test file
mut ALERT-RUNBOOK observability/alerts/kafka.rules.yml 'runbook_url: "RUNBOOK.md#KafkaBrokerDown"' "description: !!str |${NL}            runbook_url: \"RUNBOOK.md#KafkaBrokerDown\""
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml 'runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"' "description: &a >-${NL}                runbook_url: \"RUNBOOK.md#KafkaUnderReplicatedPartitions\""
keep observability/alerts/kafka.rules.yml 'runbook_url: "RUNBOOK.md#KafkaBrokerDown"' "runbook_url: 'RUNBOOK.md#KafkaBrokerDown'"
keep observability/alerts/kafka.rules.yml 'runbook_url: "RUNBOOK.md#KafkaBrokerDown"' 'runbook_url: RUNBOOK.md#KafkaBrokerDown  # unquoted, commented'
keep observability/alerts/kafka.rules.test.yml 'runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"' "runbook_url: 'RUNBOOK.md#KafkaUnderReplicatedPartitions'"
# exp_alerts matrix: omitted / bare / null / ~ / bare with a comment are UNDECLARED (RED); [], [ ], [] # c are QUIET; a list is FIRING (GREEN)
XQ='        exp_alerts: []'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml "$XQ" '        note: x'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml "$XQ" '        exp_alerts:'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml "$XQ" '        exp_alerts: null'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml "$XQ" '        exp_alerts: ~'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml "$XQ" '        exp_alerts: # nothing expected'
keep observability/alerts/kafka.rules.test.yml "$XQ" '        exp_alerts: [ ]'
keep observability/alerts/kafka.rules.test.yml "$XQ" '        exp_alerts: []  # quiet'
keep observability/alerts/kafka.rules.test.yml '        exp_alerts:
          - exp_labels: {severity: warning}' '        exp_alerts: # fires
          - exp_labels: {severity: warning}'
# a one-line flow list is a firing case (carries the link or not), a list at the key'"'"'s own column is still a list, key order is free
keep observability/alerts/kafka.rules.test.yml '        exp_alerts:
          - exp_labels: {severity: warning}
            exp_annotations:
              summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."
              runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"' '        exp_alerts: [{exp_labels: {severity: warning}, exp_annotations: {runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"}}]'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml '        exp_alerts:
          - exp_labels: {severity: warning}
            exp_annotations:
              summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."
              runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"' '        exp_alerts: [{exp_labels: {severity: warning}}]'
keep observability/alerts/kafka.rules.test.yml '        exp_alerts:
          - exp_labels: {severity: warning}
            exp_annotations:
              summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."
              runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"' '        exp_alerts:
        - exp_labels: {severity: warning}
          exp_annotations:
            summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."
            runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"'
keep observability/alerts/kafka.rules.test.yml '      - eval_time: 9m
        alertname: KafkaUnderReplicatedPartitions' '      - alertname: KafkaUnderReplicatedPartitions
        eval_time: 9m'
keep observability/alerts/kafka.rules.test.yml '      - eval_time: 9m
        alertname: KafkaUnderReplicatedPartitions
        exp_alerts:
          - exp_labels: {severity: warning}
            exp_annotations:
              summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."
              runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"' '      - exp_alerts:
          - exp_labels: {severity: warning}
            exp_annotations:
              summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."
              runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"
        eval_time: 9m
        alertname: KafkaUnderReplicatedPartitions'
# ghost firing cases: a null exp_alerts must not swallow the NEXT case'"'"'s header as an entry; an entry needs exp_labels with the rule'"'"'s severity
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml '      - eval_time: 9m
        alertname: KafkaUnderReplicatedPartitions
        exp_alerts:
          - exp_labels: {severity: warning}
            exp_annotations:
              summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."
              runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"' '      - eval_time: 9m
        alertname: KafkaUnderReplicatedPartitions
        exp_alerts:
      - alertname: KafkaUnderReplicatedPartitions
        eval_time: 10m
        runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml '          - exp_labels: {severity: warning}
            exp_annotations:
              summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."' '          - exp_annotations:
              summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."'
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml '          - exp_labels: {severity: warning}
            exp_annotations:
              summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."' '          - exp_labels: {severity: info}
            exp_annotations:
              summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."'
# two declarations of exp_alerts in one case (a duplicate YAML key)
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml "$XQ
      - eval_time: 9m" "$XQ
        exp_alerts: []
      - eval_time: 9m"
mut ALERT-RUNBOOK observability/alerts/kafka.rules.test.yml '      - eval_time: 9m
        alertname: KafkaUnderReplicatedPartitions
        exp_alerts:' '      - eval_time: 9m
        alertname: KafkaUnderReplicatedPartitions
        exp_alerts: []
        exp_alerts:'
# what RUNS, not what is written: a comment line is not the command
mut ENV bootstrap/entrypoint.sh 'conf=/etc/kafka/conf/server.dev.properties' '# conf=/etc/kafka/conf/server.dev.properties'
mut TLS-INIT bootstrap/init.sh 'openssl req -x509 -newkey rsa:3072' "# was rsa:4096${NL}  openssl req -x509 -newkey rsa:1024"
mut EXPORTER-LP compose.observability.yml '--sasl.username=exporter' "--sasl.username=zz${NL}      # --sasl.username=exporter"
mut HARDEN compose.yml 'healthcheck:' '#healthcheck:'
mut GITIGNORE .gitignore "${NL}tls/" "${NL}tls/${NL}!tls/"
mut PARITY observability/jmx/jmx-exporter.yml 'name: kafka_server_under_replicated_partitions' "help: |${NL}      name: kafka_server_under_replicated_partitions"
keep observability/jmx/jmx-exporter.yml 'name: kafka_server_under_replicated_partitions' 'name: "kafka_server_under_replicated_partitions"  # quoted, commented'
mut COMPOSE-F Makefile 'docker compose -f compose.yml -f compose.observability.yml' 'docker compose # -f compose.yml -f compose.observability.yml'
mut CI-WIRED Makefile '$(BUF) lint' '# $(BUF) lint'
mut CI-WIRED Makefile '	$(BUF) lint' "${NL}test-extra:${NL}	\$(BUF) lint${NL}check-fast-2:"
# ---- B33 review fixes
R=observability/alerts/kafka.rules.yml; TT=observability/alerts/kafka.rules.test.yml
UP='      - alert: KafkaUnderReplicatedPartitionsPersistent'
TIER2="      - alert: KafkaUnderReplicatedPartitions${NL}        expr: sum(kafka_server_under_replicated_partitions) > 1${NL}        for: 5m${NL}        labels:${NL}          severity: critical${NL}        annotations:${NL}          summary: \"x\"${NL}          runbook_url: \"RUNBOOK.md#KafkaUnderReplicatedPartitions\"${NL}${UP}"
QU='        exp_alerts: []'
FIRE2="${QU}${NL}      - eval_time: 9m${NL}        alertname: KafkaUnderReplicatedPartitions${NL}        exp_alerts: [{exp_labels: {severity: critical}, exp_annotations: {runbook_url: \"RUNBOOK.md#KafkaUnderReplicatedPartitions\"}}]"
two ok "two tiers of one alert, a firing case per tier" $R "$UP" "$TIER2" $TT "$QU" "$FIRE2"
two ALERT-RUNBOOK "two tiers, the critical tier has no firing case" $R "$UP" "$TIER2"
two ALERT-RUNBOOK "a firing case naming a severity no rule has" $R "$UP" "$TIER2" $TT "$QU" "${FIRE2/critical/info}"
# a rule without a severity label: an entry without exp_labels is fine; with a severity label it is refused (the mutation above)
two ok "a rule with no labels and a firing entry without exp_labels" $R "        labels:${NL}          severity: critical${NL}        annotations:${NL}          summary: \"Partitions have no leader" "        annotations:${NL}          summary: \"Partitions have no leader" $TT "          - exp_labels: {severity: critical}${NL}            exp_annotations:${NL}              summary: \"Partitions have no leader" "          - exp_annotations:${NL}              summary: \"Partitions have no leader"
# one finding per alert, whatever the number of undeclared cases
once $TT "$QU" "${QU}${NL}      - eval_time: 1m${NL}        alertname: KafkaUnderReplicatedPartitions${NL}      - eval_time: 2m${NL}        alertname: KafkaUnderReplicatedPartitions" 'FAIL ALERT-RUNBOOK:.*KafkaUnderReplicatedPartitions have no exp_alerts'
# the comment cut respects quotes: a " #" inside a quoted summary is text
keep $TT '        exp_alerts:
          - exp_labels: {severity: warning}
            exp_annotations:
              summary: "Partitions are under-replicated for 5 minutes. See RUNBOOK.md."
              runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"' '        exp_alerts: [{exp_labels: {severity: warning}, exp_annotations: {summary: "a # b", runbook_url: "RUNBOOK.md#KafkaUnderReplicatedPartitions"}}]'
# Makefile: a space-indented continuation, a gate behind a prerequisite target, a quoted # in a recipe stay green; a gate only in a target
# that check-fast does not depend on, or only after an unquoted #, is red
BL='	$(BUF) lint
	$(BUF) format -d --exit-code
'
keep Makefile "$BL" '	$(BUF) lint \
    && $(BUF) format -d --exit-code
'
keep Makefile '	$(BUF) lint' '	@echo "a # b"; $(BUF) lint'
two ok "a gate behind a prerequisite target of check-fast" Makefile "$BL" '' Makefile 'check-fast:' "gates:${NL}${BL}${NL}check-fast: gates"
two CI-WIRED "the gates target is not a prerequisite of check-fast" Makefile "$BL" '' Makefile '.PHONY: check-fast' "gates:${NL}${BL}${NL}.PHONY: check-fast"
mut CI-WIRED Makefile '	$(BUF) lint' '	@echo x # $(BUF) lint'
# check-fast prerequisites: a second `check-fast:` line, a trailing comment on one and a target-specific variable line stay green; a gates target no line names is red
two ok "gates behind a second check-fast: line" Makefile "$BL" '' Makefile 'check-fast:' "gates:${NL}${BL}${NL}check-fast: static${NL}check-fast: gates${NL}check-fast:"
two ok "a prerequisite line with a trailing comment" Makefile "$BL" '' Makefile 'check-fast:' "gates:${NL}${BL}${NL}check-fast: gates # deps${NL}check-fast:"
two ok "a target-specific variable line next to the prerequisite line" Makefile "$BL" '' Makefile 'check-fast:' "gates:${NL}${BL}${NL}check-fast: gates${NL}check-fast: V = x${NL}check-fast:"
two CI-WIRED "only a target-specific variable line names gates" Makefile "$BL" '' Makefile 'check-fast:' "gates:${NL}${BL}${NL}check-fast: gates = x${NL}check-fast:"
# prerequisite reading: order-only `|` (the targets after it run too), a one-level variable; anything else is ONE finding, not seven
G2="gates:${NL}${BL}${NL}"
two ok "an order-only line then a second prerequisite line" Makefile "$BL" '' Makefile 'check-fast:' "${G2}check-fast: | dir${NL}check-fast: gates${NL}check-fast:"
two ok "gates named only after the order-only bar" Makefile "$BL" '' Makefile 'check-fast:' "${G2}check-fast: static | gates${NL}check-fast:"
two ok "a variable prerequisite resolved one level" Makefile "$BL" '' Makefile 'check-fast:' "GATES = gates${NL}${G2}check-fast: \$(GATES)${NL}check-fast:"
one() { # one <label> <from> <to>...: the Makefile reader gives exactly ONE CI-WIRED line (no avalanche, no pass)
  local label="$1" out n; shift; reg_ "ONE $label" || return 0; local f="$t/kafka/Makefile" c; cp "$f" "$work/mkbk"; c="$(<"$f")"
  while (($#)); do [[ $c == *"$1"* ]] || { echo "  vacuous: '${1:0:30}'"; fail=$((fail + 1)); cp "$work/mkbk" "$f"; return; }; sub1_ "$c" "$1" "$2"; c=$REPLY; shift 2; done
  printf '%s\n' "$c" >"$f"; out="$(chk --skip-conf)"; cp "$work/mkbk" "$f"; n="$(grep -c '^FAIL CI-WIRED' <<<"$out")"
  if [[ $n == 1 ]] && grep -q 'does not follow' <<<"$out"; then echo "ONE   $label"; pass=$((pass + 1)); else echo "NOT-ONE ($n CI-WIRED lines) $label: ${out:0:160}"; fail=$((fail + 1)); fi
}
one "an unset make variable as a prerequisite" "$BL" '' 'check-fast:' "${G2}check-fast: \$(UNSET)${NL}check-fast:"
one "a make function call as a prerequisite" "$BL" '' 'check-fast:' "${G2}check-fast: \$(addprefix x,y)${NL}check-fast:"
one "a pattern prerequisite" "$BL" '' 'check-fast:' "${G2}check-fast: %.gate${NL}check-fast:"
if [[ -n $CNT ]]; then
  py="$(python3 -I -B "$here/kafka_selftest.py" "$root" "$t" 2>&1)"; pn="$(sed -n 's/^kafka_selftest.py: count \([0-9][0-9]*\)$/\1/p' <<<"$py")"
  [[ -n $pn ]] || { echo "kafka-check-selftest: kafka_selftest.py gave no count: ${py:0:200}"; exit 1; }
  N=$((N + pn))
else
  ctl="$(chk)"; grep -q 'kafka-check: ok' <<<"$ctl" || { echo "RED-CONTROL: shared tree not restored exactly: ${ctl:0:200}"; fail=$((fail + 1)); }
  py="$(python3 -I -B "$here/kafka_selftest.py" "$root" "$t" 2>&1)"; echo "$py" | grep -vE '^kafka_selftest'
  pp="$(grep -c '^RED   ' <<<"$py")"; pass=$((pass + pp))
  pf="$(sed -n 's/^kafka_selftest.py: .*, \([0-9][0-9]*\) failed$/\1/p' <<<"$py")"; ps="$(sed -n 's/^kafka_selftest.py: selected \([0-9][0-9]*\) of \([0-9][0-9]*\)$/\1 \2/p' <<<"$py")"
  if [[ -n $pf && -n $ps ]]; then fail=$((fail + pf)); S=$((S + ${ps% *})); N=$((N + ${ps#* })); else fail=$((fail + 1)); echo "kafka-check-selftest: kafka_selftest.py gave no verdict: ${py: -200}"; fi
fi
# the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as this run registered, and every selected case
# must have reported exactly once (a case that reports without registering, or registers and never reports, turns this red; checked while all is green)
if reg_ "selftest-count the count hook equals this run, every case reported once"; then
  hook="$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')"
  if [[ $hook == "$N" ]] && { ((fail > 0)) || [[ $((pass + 1)) == "$S" ]]; }; then echo "COUNT selftest-count  (the count hook equals this run, every case reported once)"; pass=$((pass + 1))
  else echo "NOT-COUNT selftest-count  (hook says '$hook', this run registered $N; selected $S, reported $((pass + fail)))"; fail=$((fail + 1)); fi
fi
[[ -z $CNT ]] || { echo "would run: $N ok"; exit 0; }
if [[ -n ${SELFTEST_ONLY:-} && $S == 0 ]]; then echo "kafka-check-selftest: SELFTEST_ONLY='$SELFTEST_ONLY' matched no case"; exit 1; fi
echo "kafka-check-selftest: $pass ok (RED with green controls), $fail failed"
((fail == 0))
