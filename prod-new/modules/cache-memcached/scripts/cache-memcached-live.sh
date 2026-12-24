#!/usr/bin/env bash
# cache-memcached-live.sh - LIVE test (needs docker + the pinned images; NOT part of the hermetic selftest).
#
# 1. dev profile up: `stats settings` of the running server equals the declared flags; UDP is off; a
#    binary-protocol request is refused; meta stampede flow (mg N / W / Z / X) works;
#    the exporter scrape has every name in observability/required-metrics.txt.
# 2. CONTROL: a server with UDP and binary ON answers the same probes (so the probes above are not vacuous).
# 3. prod overlay (compose.tls.yml): a real TLS handshake with a client certificate works; plaintext, a client
#    without a certificate are refused; ssl_min_version is proven with openssl s_client against a min=2 and a min=3 server
#    (below TLS 1.2 is refused by OpenSSL 3's own default, so the flag is only visible at 3: min=3 refuses -tls1_2, min=2 accepts it); settings equal the declared ones; the
#    exporter scrapes over mutual TLS.
# Everything runs in containers on an internal network; certificates are throwaways in a temp dir.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
unit="$here/../memcached"
cli="${CLI_IMAGE:-ps-ci:26.04}"
p="mcl$$"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/memcached-live.XXXXXX")"
cleanup() {
  docker compose -p "$p" -f "$unit/compose.yml" -f "$unit/compose.tls.yml" -f "$unit/compose.observability.yml" \
    -f "$unit/compose.observability.tls.yml" down -v --remove-orphans >/dev/null 2>&1 || true
  docker rm -f "${p}-control" "${p}-min3" "${p}-kperm" "${p}-kperm-bad" >/dev/null 2>&1 || true
  docker network rm "${p}_mc" >/dev/null 2>&1 || true
  docker volume rm "${p}-kv" >/dev/null 2>&1 || true
  rm -rf "$tmp"
}
trap cleanup EXIT
fail=0
img="$(sed -n 's/^memcached.image = //p' "$unit/image.lock"):$(sed -n 's/^memcached.tag = //p' "$unit/image.lock")@$(sed -n 's/^memcached.digest = //p' "$unit/image.lock")"

probe() { # args: mode host [config] [certdir]
  timeout 120 docker run --rm --init --cpus 1 --user "$uid:$gid" --pids-limit 100 --network "${p}_mc" -v "$tmp:/w:ro" \
    -v "$here/cache-memcached-probe.py:/p.py:ro" "$cli" python3 -I /p.py "$@" || fail=1
}
scrape() { # prints the exporter's metrics
  timeout 60 docker run --rm --init --cpus 1 --user 1000:1000 --network "${p}_mc" "$cli" curl -fsS --max-time 10 http://exporter:9150/metrics
}
[ -s "$unit/observability/required-metrics.txt" ] || { echo "FAIL observability/required-metrics.txt missing"; exit 1; }
[ -s "$unit/observability/required-metrics.txt" ] || { echo "FAIL observability/required-metrics.txt missing"; exit 1; }
required() { # fails when a name of required-metrics.txt is absent from the scrape in $1
  local f="$1" n miss=0
  while read -r n; do
    grep -q "^${n}[{ ]" "$f" || { echo "FAIL required metric absent from the scrape: $n"; miss=1; }
  done < <(sed -e 's/#.*//' -e 's/[[:space:]]*$//' "$unit/observability/required-metrics.txt" | grep -v '^$')
  [ "$miss" = 0 ] && echo "PASS every name in required-metrics.txt is in the real scrape" || fail=1
}

# The operator flow: keys are 0600, so the containers run as the uid that generated them.
uid="$(id -u)"; gid="$(id -g)"
docker run --rm --cpus 1 -u "$uid:$gid" -v "$tmp:/out" -v "$unit/tls:/t:ro" "$cli" sh /t/tls-init.sh /out
export MC_TLS_DIR="$tmp" MEMCACHED_UID="$uid" MEMCACHED_GID="$gid"

echo "== 1. dev profile =="
docker compose -p "$p" -f "$unit/compose.yml" config --format json >"$tmp/cfg.json"
docker compose -p "$p" -f "$unit/compose.yml" -f "$unit/compose.observability.yml" up -d --wait >/dev/null
probe plain memcached /w/cfg.json
sleep 2
scrape >"$tmp/scrape-plain.txt" && grep -q '^memcached_up 1' "$tmp/scrape-plain.txt" && echo "PASS exporter reports memcached_up 1" || { echo "FAIL exporter memcached_up"; fail=1; }
required "$tmp/scrape-plain.txt"
if grep -q '^memcached_slab_[a-z_]*{[^}]*slab="' "$tmp/scrape-plain.txt"; then echo "FAIL --no-collector.slab not honoured"; fail=1; else echo "PASS no per-slab series"; fi
[ -n "${MC_SCRAPE_OUT:-}" ] && cp "$tmp/scrape-plain.txt" "$MC_SCRAPE_OUT"
docker compose -p "$p" -f "$unit/compose.yml" -f "$unit/compose.observability.yml" down -v --remove-orphans >/dev/null

echo "== 2. control: UDP and binary ON =="
docker network create --internal "${p}_mc" >/dev/null
docker run -d --rm --cpus 1 --user 11211:11211 --name "${p}-control" --network "${p}_mc" --network-alias control "$img" -U 11211 -B auto -m 8 >/dev/null
sleep 1
probe control control
docker rm -f "${p}-control" >/dev/null
docker network rm "${p}_mc" >/dev/null

echo "== 3. prod overlay: TLS =="
tls=(-f "$unit/compose.yml" -f "$unit/compose.tls.yml")
docker compose -p "$p" "${tls[@]}" config --format json >"$tmp/cfg-tls.json"
docker compose -p "$p" "${tls[@]}" -f "$unit/compose.observability.yml" -f "$unit/compose.observability.tls.yml" up -d --wait >/dev/null
probe tls memcached /w/cfg-tls.json /w
sleep 2
scrape >"$tmp/scrape-tls.txt" && grep -q '^memcached_up 1' "$tmp/scrape-tls.txt" && echo "PASS exporter reports memcached_up 1 over mutual TLS" || { echo "FAIL exporter over TLS"; fail=1; }

tlsver() { # host flag -> negotiated protocol, or "refused"
  local out
  out="$(timeout 60 docker run --rm --init --cpus 1 --user "$uid:$gid" --network "${p}_mc" -v "$tmp:/w:ro" "$cli" sh -c \
    "openssl s_client -connect $1:11211 $2 -servername memcached -cert /w/client.crt -key /w/client.key -CAfile /w/ca.crt </dev/null 2>&1" || true)"
  echo "$out" | grep -oE 'New, TLSv1\.[23]' | head -1 | cut -d' ' -f2 || true
}
expect_ver() { # label host flag want ("" = refused)
  local got; got="$(tlsver "$2" "$3")"
  if [ "$got" = "$4" ]; then echo "PASS $1: $3 -> ${got:-refused}"; else echo "FAIL $1: $3 gave '${got:-refused}', wanted '${4:-refused}'"; fail=1; fi
}
docker run -d --rm --cpus 1 --name "${p}-min3" --network "${p}_mc" --network-alias min3 -v "$tmp:/c:ro" --user "$uid:$gid" "$img" \
  -U 0 -B ascii -m 8 -Z -o ssl_chain_cert=/c/server.crt,ssl_key=/c/server.key,ssl_ca_cert=/c/ca.crt,ssl_verify_mode=2,ssl_min_version=3 >/dev/null
sleep 2
expect_ver "min=2 (prod overlay)" memcached -tls1_2 TLSv1.2
expect_ver "min=2 (prod overlay)" memcached -tls1_3 TLSv1.3
expect_ver "min=3 control server" min3 -tls1_3 TLSv1.3
expect_ver "min=3 control server refuses 1.2" min3 -tls1_2 ""

echo "== 4. key permissions inside Linux (named volume; Docker Desktop bind mounts hide this) =="
docker volume create "${p}-kv" >/dev/null
docker run --rm -u 0 -v "${p}-kv:/o" "$cli" chown 11211:11211 /o
docker run --rm --cpus 1 -u 11211:11211 -v "${p}-kv:/o" -v "$unit/tls:/t:ro" "$cli" sh /t/tls-init.sh /o >/dev/null
vol=(-v "${p}-kv:/c:ro")
modes="$(docker run --rm -u 0 "${vol[@]}" "$cli" sh -c 'stat -c "%a %n" /c /c/server.key /c/client.key /c/server.crt' | tr '\n' ' ')"
[ "$modes" = "700 /c 600 /c/server.key 600 /c/client.key 644 /c/server.crt " ] && echo "PASS modes: dir 700, keys 600, cert 644" || { echo "FAIL modes: $modes"; fail=1; }
docker run --rm --cpus 1 -u 11211:11211 "${vol[@]}" "$cli" test -r /c/server.key && echo "PASS control: the owner uid reads server.key" || { echo "FAIL owner uid cannot read server.key"; fail=1; }
if docker run --rm --cpus 1 -u 1000:1000 "${vol[@]}" "$cli" sh -c 'cat /c/server.key >/dev/null 2>&1 || test -r /c/server.key'; then echo "FAIL another uid reads server.key"; fail=1; else echo "PASS another uid (1000) is refused"; fi
kargs=(-U 0 -B ascii -m 8 -Z -o "ssl_chain_cert=/c/server.crt,ssl_key=/c/server.key,ssl_ca_cert=/c/ca.crt,ssl_verify_mode=2,ssl_min_version=2")
docker run -d --rm --cpus 1 --name "${p}-kperm" --network "${p}_mc" --network-alias kperm "${vol[@]}" --user 11211:11211 "$img" "${kargs[@]}" >/dev/null
sleep 2
hs="$(timeout 60 docker run --rm --init --cpus 1 -u 11211:11211 --network "${p}_mc" "${vol[@]}" "$cli" sh -c \
  'openssl s_client -connect kperm:11211 -servername memcached -cert /c/client.crt -key /c/client.key -CAfile /c/ca.crt </dev/null 2>&1' || true)"
grep -q 'Verification: OK\|Verify return code: 0' <<<"$hs" && echo "PASS TLS server runs with the 0600 key at uid 11211 (handshake ok)" || { echo "FAIL TLS with 0600 key at the owner uid"; fail=1; }
docker run -d --name "${p}-kperm-bad" --network "${p}_mc" "${vol[@]}" --user 1000:1000 "$img" "${kargs[@]}" >/dev/null
sleep 2
[ "$(docker inspect -f '{{.State.Running}}' "${p}-kperm-bad")" = false ] && echo "PASS the same server at uid 1000 cannot start (key unreadable)" || { echo "FAIL server at uid 1000 started"; fail=1; }

[ "$fail" = 0 ] && echo "cache-memcached-live: OK" || echo "cache-memcached-live: FAIL"
exit "$fail"
