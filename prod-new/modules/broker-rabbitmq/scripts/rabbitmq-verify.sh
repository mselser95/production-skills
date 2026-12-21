#!/usr/bin/env bash
# rabbitmq-verify.sh - the tech's own validators over the module's files, in pinned containers.
#   * docker compose config -q                  the compose file
#   * promtool check rules / test rules         alert expressions and their unit tests (pinned Prometheus image)
# Needs docker; the Prometheus image is pulled by digest on first use. No cloud account.
# NOT here (second pass): `rabbitmq-diagnostics check_config`-style validation of conf/rabbitmq.conf; the
# running broker is the only validator proven so far (scripts/rabbitmq-live.sh boots it with the real files).
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/rabbitmq
lock() { sed -n "s/^$1[[:space:]]*=[[:space:]]*//p" "$here/image.lock" | head -n1; }
prom="$(lock prometheus.image):$(lock prometheus.tag)@$(lock prometheus.digest)"
fails=0
ok() { echo "OK    $1"; }
bad() { echo "FAIL  $1"; fails=$((fails+1)); }
run() { timeout 60 docker run --rm --init --cpus 1 --memory 512m --pids-limit 400 --user "$(id -u):$(id -g)" "$@"; }
alerts=$here/observability/alerts

tmp=$(mktemp -d "${TMPDIR:-/tmp}/pskl-rabbitmq-verify.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
if ( cd "$here" && RABBITMQ_SECRETS_DIR="$tmp" docker compose -f compose.yml config -q ) >"$tmp/compose.log" 2>&1; then
  ok "docker compose config -q"
else
  cat "$tmp/compose.log"; bad "compose config"
fi
rc=0
out=$(run --entrypoint promtool -v "$alerts:/a:ro" "$prom" check rules /a/rabbitmq.rules.yml 2>&1) || rc=$?
[ "$rc" -eq 0 ] && ok "promtool check rules" || { echo "$out" | tail -n 8; bad "promtool check rules (rc=$rc)"; }
rc=0
out=$(run --entrypoint promtool -v "$alerts:/a:ro" -w /tmp "$prom" test rules /a/rabbitmq.rules.test.yml 2>&1) || rc=$?
[ "$rc" -eq 0 ] && ok "promtool test rules (firing and quiet cases)" || { echo "$out" | tail -n 8; bad "promtool test rules (rc=$rc)"; }
echo "rabbitmq-verify: FAIL $fails"
[ "$fails" -eq 0 ]
