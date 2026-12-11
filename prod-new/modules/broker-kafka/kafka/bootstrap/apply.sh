#!/usr/bin/env bash
# apply.sh - converge the cluster to topics/topics.yaml: topics, topic configs and the ACLs derived from the
# producers/consumers lists. Idempotent (--if-not-exists + --alter --add-config + ACL add). Runs the broker image's
# own tools INSIDE the broker container as the admin principal. Profile dev (default here) = one broker.
#   apply.sh [apply|drift] [dev|prod]
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"
mode="${1:-apply}"; profile="${2:-dev}"
ctr="${KAFKA_PROJECT:-pskafka}-kafka"
case "$mode" in
  apply)
    # The plan is argv lists (NUL separated, an empty arg ends a command): no shell ever sees a value from the YAML.
    tmp="$(mktemp "${TMPDIR:-/tmp}/kafka-plan.XXXXXX")"; trap 'rm -f -- "$tmp"' EXIT
    "$root/scripts/kafka-py.sh" plan kafka/topics/topics.yaml --profile "$profile" >"$tmp" || exit 1
    [[ -s $tmp ]] || { echo "empty plan" >&2; exit 1; }
    args=()
    while IFS= read -r -d '' a; do
      if [[ -z $a ]]; then
        docker exec -e KAFKA_OPTS= -e KAFKA_HEAP_OPTS="-Xmx192m -XX:TieredStopAtLevel=1" "$ctr" ${args[@]+"${args[@]}"} </dev/null >/dev/null || { echo "FAIL: ${args[*]:0:3}" >&2; exit 1; }
        args=()
      else args+=("$a"); fi
    done <"$tmp" ;;
  drift)
    # Shown by the broker itself: one `Topic: ...` line per topic with its topic-level configs.
    docker exec "$ctr" sh -c 'KAFKA_OPTS= KAFKA_HEAP_OPTS="-Xmx192m -XX:TieredStopAtLevel=1" /opt/kafka/bin/kafka-topics.sh --bootstrap-server kafka:9092 --command-config /etc/kafka/conf/client-admin.properties --describe' \
      | "$root/scripts/kafka-py.sh" drift kafka/topics/topics.yaml --profile "$profile" ;;
  *) echo "usage: apply.sh [apply|drift] [dev|prod]" >&2; exit 2 ;;
esac
