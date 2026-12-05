#!/bin/sh
# fetch-jmx-agent.sh - download the jmx_prometheus_javaagent jar named in image.lock and verify its sha256.
# A jar that does not match is deleted and the script fails: a supply-chain pin, not a hint.
set -eu
lock="${LOCK:-image.lock}"
url="$(sed -n 's/^jmx.url *= *//p' "$lock")"; want="$(sed -n 's/^jmx.sha256 *= *//p' "$lock")"
out="observability/jmx/jmx_prometheus_javaagent.jar"
if [ ! -s "$out" ]; then
  mkdir -p observability/jmx
  wget -q -O "$out" "$url"
fi
have="$(sha256sum "$out" | cut -d' ' -f1)"
[ "$have" = "${want#sha256:}" ] || { rm -f "$out"; echo "FAIL JMX-SHA: $have != $want" >&2; exit 1; }
echo "jmx agent ok: $have"
