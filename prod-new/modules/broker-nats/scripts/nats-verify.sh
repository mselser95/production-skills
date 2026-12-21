#!/usr/bin/env bash
# nats-verify.sh - the tech's own validators over the module's files, in pinned containers.
#   * docker compose config -q            both compose files
#   * nats-server -t -c                   server.conf with the example accounts; plus a NEGATIVE
#                                         control: an unknown field must make -t exit non-zero.
#                                         The exit code is read from the docker run directly
#                                         (no pipe: `| tail` would replace it with tail's).
#   * promtool check rules / test rules   alert expressions and their unit tests
# Needs docker and the pinned images (pulled by digest on first use). No cloud account.
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/nats
lock() { sed -n "s/^$1[[:space:]]*=[[:space:]]*//p" "$here/image.lock" | head -n1; }
srv="$(lock server.image):$(lock server.tag)@$(lock server.digest)"
prom="$(lock prometheus.image):$(lock prometheus.tag)@$(lock prometheus.digest)"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pskl-nats-verify.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
fails=0
ok() { echo "OK    $1"; }
bad() { echo "FAIL  $1"; fails=$((fails+1)); }
run() { timeout 60 docker run --rm --init --cpus 1 --memory 512m --pids-limit 800 --user "$(id -u):$(id -g)" "$@"; }

( cd "$here" && docker compose -f compose.yml config -q && docker compose -f compose.yml -f compose.observability.yml config -q ) \
  >"$tmp/compose.log" 2>&1 && ok "docker compose config -q (base and observability)" || { cat "$tmp/compose.log"; bad "compose config"; }

mkdir -p "$tmp/good" "$tmp/bad"; chmod 755 "$tmp/good" "$tmp/bad"
cp "$here/conf/server.conf" "$tmp/good/server.conf"; cp "$here/secrets/auth.example.conf" "$tmp/good/auth.conf"
cp "$tmp/good/"* "$tmp/bad/"; printf 'bogus_key: 1\n' >> "$tmp/bad/server.conf"
chmod 644 "$tmp/good/"* "$tmp/bad/"*
out=$(run --user 10001:10001 -v "$tmp/good:/etc/nats:ro" "$srv" -t -c /etc/nats/server.conf 2>&1); rc=$?
[ $rc -eq 0 ] && ok "nats-server -t -c server.conf: exit $rc ($(echo "$out" | tail -n1 | cut -c1-80))" || { echo "$out" | tail -n 5; bad "nats-server -t rejected the shipped config (exit $rc)"; }
out=$(run --user 10001:10001 -v "$tmp/bad:/etc/nats:ro" "$srv" -t -c /etc/nats/server.conf 2>&1); rc=$?
if [ $rc -ne 0 ] && grep -q 'unknown field "bogus_key"' <<<"$out"; then ok "negative control: -t exits $rc on an unknown field"
else bad "negative control: -t exit $rc, output: $(echo "$out" | tail -n 2)"; fi

run --entrypoint promtool -v "$here/observability/alerts:/a:ro" "$prom" check rules /a/nats.rules.yml >"$tmp/pt1.log" 2>&1 \
  && ok "promtool check rules" || { tail -n 8 "$tmp/pt1.log"; bad "promtool check rules"; }
run --entrypoint promtool -v "$here/observability/alerts:/a:ro" "$prom" test rules /a/nats.rules.test.yml >"$tmp/pt2.log" 2>&1 \
  && ok "promtool test rules: $(grep -Eo 'SUCCESS|FAILED' "$tmp/pt2.log" | head -n1)" || { tail -n 15 "$tmp/pt2.log"; bad "promtool test rules"; }
echo "nats-verify: FAIL $fails"
[ $fails -eq 0 ]
