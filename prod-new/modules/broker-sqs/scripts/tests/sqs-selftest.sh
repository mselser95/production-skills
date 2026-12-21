#!/usr/bin/env bash
# sqs-selftest.sh - hermetic selftest of sqs-check.sh and gen-sqs.py against the REAL module files.
# One mutation per rule; each mutant must go RED with the expected `FAIL <RULE>` line, after a GREEN control
# (an unmutated copy placed the same way). A patch that changes nothing is a failure. No docker, no network.
# Final line: `N ok, M failed`.
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"; mod="$(cd "$here/../.." && pwd)"
tmp="$(mktemp -d)"; trap 'rm -rf "$tmp"' EXIT
ok=0; bad=0
pass() { ok=$((ok + 1)); echo "ok   $1"; }
failc() { bad=$((bad + 1)); echo "FAIL $1 $2"; }
# SELFTEST_ONLY=<regex> runs only the cases whose "<RULE> <label>" (a mutation) or label (any other case) matches, and FAILS when it matches none; an
# unselected case does none of its work. SELFTEST_COUNT_ONLY=1 prints `would run: N ok` (N = every case the full run reports, the filter ignored) and exits 0
# before any case executes. Every case registers through reg_ and reports exactly once; the last case checks that, and the hook against this run.
CNT=${SELFTEST_COUNT_ONLY:-}; N=0; S=0
sel() { [ -z "${SELFTEST_ONLY:-}" ] || [[ "$1" =~ $SELFTEST_ONLY ]]; }
reg_() { N=$((N + 1)); [ -z "$CNT" ] || return 1; sel "$1" || return 1; S=$((S + 1)); }

d="$tmp/base"; mkdir -p "$d"; [ -n "$CNT" ] || (cd "$mod" && tar -cf - --exclude=.DS_Store --exclude=__pycache__ module.json sqs scripts) | (cd "$d" && tar -xf -)
edit() { # file old new  (replace first occurrence; refuse a no-op)
  python3 -I -c '
import sys
p, old, new = sys.argv[1:4]
t = open(p).read()
if old not in t: sys.exit("no-op patch: %r not in %s" % (old, p))
open(p, "w").write(t.replace(old, new, 1))' "$@"
}

if reg_ "control: unmutated copy is GREEN"; then
  if out="$(bash "$d/scripts/sqs-check.sh" "$d" 2>&1)"; then pass "control: unmutated copy is GREEN"; else failc "control" "$out"; fi
fi

# One shared copy: each mutant edits one file in place, runs the check, restores the file from a backup.
mut() { # label rule file old new
  local label="$1" rule="$2" f="$3" old="$4" new="$5" out rc
  reg_ "$rule $label" || return 0
  cp "$d/$f" "$tmp/bak"
  if ! out="$(edit "$d/$f" "$old" "$new" 2>&1)"; then failc "$label" "$out"; return; fi
  out="$(SQS_ONLY="$rule" bash "$d/scripts/sqs-check.sh" "$d" 2>&1)"; rc=$?
  cp "$tmp/bak" "$d/$f"
  if [[ $rc -ne 0 && $out == *"FAIL $rule"* ]]; then pass "$label -> RED ($rule)"; else failc "$label" "(rc=$rc, wanted FAIL $rule) ${out:0:200}"; fi
  [[ $rc -ne 0 && $out == *"FAIL $rule"* ]] && echo "MUTATION-RED: $rule/$label"
}

if reg_ "unknown SQS_ONLY -> rc 2"; then
  SQS_ONLY=bogus bash "$d/scripts/sqs-check.sh" "$d" >/dev/null 2>&1; rc=$?
  if [[ $rc -eq 2 ]]; then pass "unknown SQS_ONLY -> rc 2"; else failc "unknown SQS_ONLY" "(rc=$rc, wanted 2)"; fi
fi
if reg_ "known SQS_ONLY, green control"; then
  SQS_ONLY=POLICY bash "$d/scripts/sqs-check.sh" "$d" >/dev/null 2>&1 && pass "known SQS_ONLY, green control" || failc "known SQS_ONLY" "rc!=0"
fi

Q=sqs/queues.yaml; C=sqs/compose.yml; L=sqs/image.lock; P=sqs/policies
mut "wait_time 0"                GEN "$Q" "receive_wait_time_seconds: 20" "receive_wait_time_seconds: 0"
mut "name carries .fifo"         GEN "$Q" "name: orders" "name: orders.fifo"
mut "max_receive_count 0"        GEN "$Q" "max_receive_count: 5" "max_receive_count: 0"
mut "max_receive_count 1001"     GEN "$Q" "max_receive_count: 3" "max_receive_count: 1001"
mut "DLQ retention <= source"    GEN "$Q" "dlq_message_retention_seconds: 1209600" "dlq_message_retention_seconds: 345600"
mut "visibility < 6 x p99"       GEN "$Q" "visibility_timeout_seconds: 60" "visibility_timeout_seconds: 59"
mut "sse kms refused"            GEN "$Q" "sse: sqs" "sse: kms"
mut "duplicate queues header"    GEN "$Q" "queues:
  - name: orders" "queues:
queues:
  - name: orders"
mut "leading-zero integer"       GEN "$Q" "max_receive_count: 5" "max_receive_count: 05"
mut "dedup on standard queue"    GEN "$Q" "content_based_deduplication: false
    visibility_timeout_seconds: 120" "content_based_deduplication: true
    visibility_timeout_seconds: 120"
mut "hand-edited elasticmq.conf" GEN sqs/elasticmq.conf "maxReceiveCount = 5" "maxReceiveCount = 9"
mut "hand-edited tfvars"         GEN sqs/terraform/queues.auto.tfvars.json '"max_receive_count": 3' '"max_receive_count": 30'
mut "tag-only digest"            PIN-LOCK "$L" "elasticmq.digest = sha256:e4580ab9" "elasticmq.digest = latest:e4580ab9"
mut "tag latest"                 PIN-LOCK "$L" "elasticmq.tag = 1.7.1" "elasticmq.tag = latest"
mut "compose digest differs"     PIN-COMPOSE "$C" "@sha256:e4580ab9" "@sha256:e4580ab8"
mut "bind 0.0.0.0"               COMPOSE-HARDEN "$C" '"127.0.0.1:9324:9324"' '"0.0.0.0:9324:9324"'
mut "read_only dropped"          COMPOSE-HARDEN "$C" "read_only: true" "read_only: false"
mut "cap_drop dropped"           COMPOSE-HARDEN "$C" "cap_drop: [ALL]" "cap_add: [NET_ADMIN]"
mut "no-new-privileges dropped"  COMPOSE-HARDEN "$C" 'no-new-privileges:true' 'seccomp:unconfined'
mut "root user"                  COMPOSE-HARDEN "$C" 'user: "10001:10001"' 'user: "0:0"'
mut "SecureTransport deny gone"  POLICY "$P/queue-policy.tmpl.json" '"aws:SecureTransport": "false"' '"aws:SecureTransport": "true"'
mut "producer gets sqs:*"        POLICY "$P/iam-producer.tmpl.json" '"Action": ["sqs:SendMessage", "sqs:GetQueueUrl"]' '"Action": ["sqs:*"]'
mut "producer may receive"       POLICY "$P/iam-producer.tmpl.json" '"sqs:SendMessage", "sqs:GetQueueUrl"' '"sqs:SendMessage", "sqs:ReceiveMessage"'
mut "consumer may send"          POLICY "$P/iam-consumer.tmpl.json" '"sqs:ReceiveMessage",' '"sqs:SendMessage", "sqs:ReceiveMessage",'
mut "Allow to Principal *"       POLICY "$P/queue-policy.tmpl.json" '"Principal": {"AWS": "${PRODUCER_ROLE_ARN}"}' '"Principal": "*"'
mut "Resource * in consumer"     POLICY "$P/iam-consumer.tmpl.json" '"sqs:GetQueueUrl"],
      "Resource": "${QUEUE_ARN}"' '"sqs:GetQueueUrl"],
      "Resource": "*"'
mut "Allow AWS list *"           POLICY "$P/queue-policy.tmpl.json" '"Principal": {"AWS": "${PRODUCER_ROLE_ARN}"}' '"Principal": {"AWS": ["*"]}'
mut "NotPrincipal on Allow"      POLICY "$P/queue-policy.tmpl.json" '"Principal": {"AWS": "${PRODUCER_ROLE_ARN}"}' '"NotPrincipal": {"AWS": "${PRODUCER_ROLE_ARN}"}'
mut "AWS * plus Service"         POLICY "$P/queue-policy.tmpl.json" '"Principal": {"AWS": "${PRODUCER_ROLE_ARN}"}' '"Principal": {"AWS": "*", "Service": "sns.amazonaws.com"}'
mut "NotAction on producer"      POLICY "$P/iam-producer.tmpl.json" '"Action": ["sqs:SendMessage", "sqs:GetQueueUrl"]' '"NotAction": ["sqs:DeleteQueue"]'
mut "producer sqs:Receive*"      POLICY "$P/iam-producer.tmpl.json" '"sqs:SendMessage", "sqs:GetQueueUrl"' '"sqs:SendMessage", "sqs:Receive*"'
mut "producer SQS:ReceiveMessage" POLICY "$P/iam-producer.tmpl.json" '"sqs:SendMessage", "sqs:GetQueueUrl"' '"sqs:SendMessage", "SQS:ReceiveMessage"'
mut "Sid renamed + receive"      POLICY "$P/queue-policy.tmpl.json" '"Sid": "AllowProducerRole",
      "Effect": "Allow",
      "Principal": {"AWS": "${PRODUCER_ROLE_ARN}"},
      "Action": ["sqs:SendMessage", "sqs:GetQueueUrl"]' '"Sid": "Zzz",
      "Effect": "Allow",
      "Principal": {"AWS": "${PRODUCER_ROLE_ARN}"},
      "Action": ["sqs:SendMessage", "sqs:ReceiveMessage"]'
mut "Resource arn wildcard"      POLICY "$P/iam-consumer.tmpl.json" '"sqs:GetQueueUrl"],
      "Resource": "${QUEUE_ARN}"' '"sqs:GetQueueUrl"],
      "Resource": "arn:aws:sqs:*:*:*"'
mut "deny Action narrowed"       POLICY "$P/iam-consumer.tmpl.json" '"Action": "sqs:*"' '"Action": "sqs:SendMessage"'
mut "deny Resource narrowed"     POLICY "$P/queue-policy.tmpl.json" '"Resource": "${QUEUE_ARN}",
      "Condition"' '"Resource": "${QUEUE_ARN}-x",
      "Condition"'
mut "deny Principal narrowed"    POLICY "$P/queue-policy.tmpl.json" '"Principal": "*"' '"Principal": {"AWS": "arn:aws:iam::123456789012:root"}'
mut "access key id in tree"      SECRETS sqs/README.md "# broker-sqs" "# broker-sqs AKIA""ABCDEFGHIJKLMNOP"
mut "non-dummy credential"       SECRETS sqs/secrets/aws_credentials.example "aws_secret_access_key = test" "aws_secret_access_key = abc123"
mut "AWS_ var in compose"        SECRETS "$C" "    restart:" "    environment:
      AWS_SECRET_ACCESS_KEY: x
    restart:"
mut "metric missing in yace"     OBS sqs/observability/yace.yml "- name: ApproximateAgeOfOldestMessage" "- name: SomethingElse"
mut "metric unused by rules"     OBS sqs/observability/required-metrics.txt "NumberOfMessagesSent aws_sqs_number_of_messages_sent_sum" "NumberOfMessagesSent aws_sqs_unused_metric"
mut "runbook section renamed"    OBS sqs/observability/RUNBOOK.md "## SqsDlqNotEmpty" "## DlqNotEmpty"

# the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as this run registered, and every selected
# case must have reported exactly once (a case that reports without reg_, or registers and never reports, turns this red)
if reg_ "selftest-count: the count hook equals this run, every case reported once"; then
  hook="$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')"
  if [[ $hook == "$N" && $((ok + bad + 1)) == "$S" ]]; then pass "selftest-count: the count hook equals this run, every case reported once"
  else failc "selftest-count" "(hook says '$hook', this run registered $N; selected $S, reported $((ok + bad)))"; fi
fi
[[ -z $CNT ]] || { echo "would run: $N ok"; exit 0; }
if [[ -n ${SELFTEST_ONLY:-} && $S == 0 ]]; then echo "sqs-selftest: SELFTEST_ONLY='$SELFTEST_ONLY' matched no case"; exit 1; fi
echo "$ok ok, $bad failed"
[[ $bad -eq 0 ]]
