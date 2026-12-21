#!/usr/bin/env bash
# sqs-live.sh - REAL round trip: `docker compose -f sqs/compose.yml up --wait` (so compose.yml itself, its
# hardening and healthcheck, is exercised) with the GENERATED config, then a pinned aws-cli container does ListQueues == queues.yaml, send/receive, redrive to the
# DLQ after max_receive_count, FIFO dedup + order. Needs docker. NOT in the hermetic selftest.
# Containers/network are named sqsl-*-$$ and removed on exit. Last line `sqs-live: N FAIL`.
set -uo pipefail
src="${BASH_SOURCE[0]}"; [[ $src == */* ]] || src="./$src"
here="$(cd "${src%/*}" && pwd)"; s="$here/../sqs"
lock="$s/image.lock"
val() { sed -n "s/^$1 = //p" "$lock" | head -1; }
ref() { echo "$(val "$1.image"):$(val "$1.tag")@$(val "$1.digest")"; }
proj="sqsl$$"; cf="$s/compose.yml"; net="${proj}_default"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/sqsl.XXXXXX")"
cleanup() { docker compose -p "$proj" -f "$cf" down -v --remove-orphans >/dev/null 2>&1; rm -rf "$scratch"; }
trap cleanup EXIT
python3 -I "$here/gen-sqs.py" --root "$s" --check || { echo "FAIL generated files stale"; exit 1; }
expect="$(python3 -I -c '
import json,sys
o=[]
for k,q in json.load(open(sys.argv[1]))["queues"].items():
    sfx=".fifo" if q["fifo"] else ""
    o+=[k+sfx,k+"-dlq"+sfx]
print(" ".join(sorted(o))+" ")' "$s/terraform/queues.auto.tfvars.json")"
cp "$s/secrets/aws_credentials.example" "$scratch/credentials"; chmod 644 "$scratch/credentials"

cat >"$scratch/client.sh" <<'SH'
fails=0
pass() { echo "PASS $1"; }
bad() { echo "FAIL $1 ${2:-}"; fails=$((fails + 1)); }
eq() { if [ "$2" = "$3" ]; then pass "$1"; else bad "$1" "(want '$3' got '$2')"; fi; }
url() { aws sqs get-queue-url --queue-name "$1" --query QueueUrl --output text; }
count() { aws sqs get-queue-attributes --queue-url "$1" --attribute-names ApproximateNumberOfMessages --query Attributes.ApproximateNumberOfMessages --output text; }
for i in $(seq 1 30); do aws sqs list-queues >/dev/null 2>&1 && break; sleep 1; done
got="$(aws sqs list-queues --query 'QueueUrls[]' --output text | tr '\t' '\n' | sed 's|.*/||' | sort | tr '\n' ' ')"
eq list-queues-equals-definitions "$got" "$EXPECT"
ev="$(url events)"; evd="$(url events-dlq)"
aws sqs send-message --queue-url "$ev" --message-body hello >/dev/null
r="$(aws sqs receive-message --queue-url "$ev" --wait-time-seconds 2 --visibility-timeout 1 --query 'Messages[0].Body' --output text)"
eq standard-send-receive "$r" hello
sleep 2
r="$(aws sqs receive-message --queue-url "$ev" --wait-time-seconds 2 --visibility-timeout 1 --query 'Messages[0].Body' --output text)"
eq redelivery-after-visibility-timeout "$r" hello
sleep 2
aws sqs receive-message --queue-url "$ev" --visibility-timeout 1 >/dev/null   # 3rd receive = max_receive_count
sleep 2
r="$(aws sqs receive-message --queue-url "$ev" --wait-time-seconds 1 --query 'Messages[0].Body' --output text)"
eq source-empty-after-max-receive-count "$r" None
eq message-in-dlq "$(count "$evd")" 1
# FIFO: dedup of a repeated deduplication id, order inside a group
fo="$(url orders.fifo)"
for b in "a d1" "a-again d1" "c d2"; do set -- $b
  aws sqs send-message --queue-url "$fo" --message-body "$1" --message-group-id g1 --message-deduplication-id "$2" >/dev/null; done
eq fifo-dedup-drops-repeat "$(count "$fo")" 2
r="$(aws sqs receive-message --queue-url "$fo" --max-number-of-messages 10 --wait-time-seconds 2 --query 'Messages[].Body' --output text | tr '\t' ' ')"
eq fifo-order-in-group "$r" "a c"
# FIFO queue refuses a send without MessageGroupId
if aws sqs send-message --queue-url "$fo" --message-body x --message-deduplication-id d9 >/dev/null 2>&1; then bad fifo-requires-group-id; else pass fifo-requires-group-id; fi
# redrive-allow policy: accepted as an attribute? enforced? (informational, see README)
dd="$(url orders-dlq.fifo)"
arn="$(aws sqs get-queue-attributes --queue-url "$evd" --attribute-names QueueArn --query Attributes.QueueArn --output text)"
if aws sqs set-queue-attributes --queue-url "$evd" --attributes '{"RedriveAllowPolicy":"{\"redrivePermission\":\"denyAll\"}"}' >/dev/null 2>&1; then
  echo "INFO RedriveAllowPolicy attribute accepted"
  if aws sqs create-queue --queue-name probe-redrive --attributes "{\"RedrivePolicy\":\"{\\\"deadLetterTargetArn\\\":\\\"$arn\\\",\\\"maxReceiveCount\\\":\\\"3\\\"}\"}" >/dev/null 2>&1; then
    echo "INFO redrive-allow denyAll NOT enforced (a new source queue attached to the DLQ)"; else echo "INFO redrive-allow denyAll enforced"; fi
else echo "INFO RedriveAllowPolicy attribute rejected"; fi
echo "client: $fails FAIL"
[ "$fails" -eq 0 ]
SH

docker compose -p "$proj" -f "$cf" up -d --wait --wait-timeout 60 >/dev/null 2>&1 || { echo "FAIL compose up/healthy"; docker compose -p "$proj" -f "$cf" logs 2>&1 | tail -n 15; exit 1; }
echo "PASS compose-up-healthy"
mq="$(docker compose -p "$proj" -f "$cf" ps -q sqs)"
rc=0
timeout 80 docker run --rm --init --name "sqsl-cli-$$" --cpus 1 --memory 1g --pids-limit 800 --user "$(id -u):$(id -g)" -e HOME=/tmp --network "$net" \
  -e AWS_ENDPOINT_URL_SQS="http://sqs:9324" -e AWS_DEFAULT_REGION=us-east-1 -e AWS_SHARED_CREDENTIALS_FILE=/creds \
  -e AWS_PAGER= -e EXPECT="$expect" \
  -v "$scratch/credentials:/creds:ro" -v "$scratch/client.sh:/client.sh:ro" --entrypoint sh "$(ref awscli)" /client.sh || rc=1
uid="$(docker exec "$mq" sh -c 'grep "^Uid:" /proc/1/status' 2>/dev/null | tr -s '[:space:]' ' ')"
case "$uid" in "Uid: 10001 "*) echo "PASS emulator-runs-non-root ($uid)";; *) echo "FAIL emulator-runs-non-root ($uid)"; rc=1;; esac
[[ $rc -eq 0 ]] && echo "sqs-live: 0 FAIL" || { docker logs "$mq" 2>&1 | tail -n 15; echo "sqs-live: FAIL"; }
exit $rc
