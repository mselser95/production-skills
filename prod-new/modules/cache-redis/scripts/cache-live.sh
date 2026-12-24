#!/usr/bin/env bash
# cache-live.sh - LIVE proof against the real pinned images (Docker needed; NOT hermetic,
# NOT part of the selftest). Starts the module's own compose files in a scratch copy with
# generated TEST secrets, then checks:
#   1. the server starts with the config and CONFIG GET equals conf/expected-config.txt
#   2. ACL: default user refused (NOAUTH), app user gets NOPERM on FLUSHALL, KEYS, CONFIG,
#      DEBUG, SHUTDOWN and on keys outside app:*, and CAN do its own work
#   3. TLS only: a plaintext client and an untrusted-CA client get no PONG
#   4. cache profile evicts under maxmemory (allkeys-lfu) and a restart empties it
#   5. the exporter scrape contains every name in observability/required-metrics.txt and
#      the monitor user produced no ACL denial
#   6. durable overlay: noeviction answers OOM at maxmemory, AOF on, data survives a restart
#   7. promtool check rules + test rules in the pinned prometheus image
#   (the guarded operations and the app role's denials of scripting are proven in scripts/cache-guards-live.sh)
# Containers are named mcr-cache-*; only those are removed. Exit 0 = all green.
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
U="$ROOT/redis"
P="mcr-cache"
CT="$P-valkey-1"
EX="$P-exporter-1"
S="$(mktemp -d "${TMPDIR:-/tmp}/cache-live.XXXXXX")"
fail=0; pass=0
ok()  { pass=$((pass+1)); echo "PASS  [${SECONDS}s] $*"; }
bad() { fail=$((fail+1)); echo "FAIL  $*"; }
lockv() { grep -E "^$2 *=" "$1" | head -1 | sed 's/^[^=]*= *//'; }
PROM="$(lockv "$U/observability/image.lock" prometheus.image):$(lockv "$U/observability/image.lock" prometheus.tag)@$(lockv "$U/observability/image.lock" prometheus.digest)"
DC() { (cd "$S/redis" && docker compose -p "$P" "$@"); }
cleanup() { DC -f compose.yml -f compose.durable.yml -f compose.observability.yml down -v --remove-orphans >/dev/null 2>&1; rm -r "$S" 2>/dev/null; }
trap cleanup EXIT

cp -R "$U" "$S/redis"
# test secrets, generated inside a pinned container (openssl there, never the host's)
docker run --rm --init --cpus 1 --memory 512m --user 1000 --entrypoint bash -v "$S/redis:/w" ps-ci:26.04 \
  -c 'cd /w && bash bootstrap/tls-init.sh && bash bootstrap/gen-acl.sh' >"$S/gen.txt" 2>&1 || { echo "FAIL  secret generation"; exit 1; }
export CACHE_UID=1000 CACHE_GID=1000   # the generating uid owns the 0600 secret files; compose runs as it
VIMG="$(lockv "$U/image.lock" valkey.image):$(lockv "$U/image.lock" valkey.tag)@$(lockv "$U/image.lock" valkey.digest)"
grep -q 'tls_cert: OK' "$S/gen.txt" && ok "openssl verify -x509_strict accepts the test chain" || bad "x509_strict rejects the test chain"
# Linux permission semantics (a tmpfs inside the container, so Docker Desktop's file sharing cannot hide them):
# a 0600 file owned by 1000 is unreadable for the image's own user 999 (why compose runs as CACHE_UID), readable once owned by 999.
pp="$(docker run --rm --user 0 --entrypoint sh --tmpfs /p "$VIMG" -c 'echo secretdata >/p/f; chown 1000:1000 /p/f; chmod 600 /p/f; su valkey -s /bin/sh -c "cat /p/f" 2>&1; echo ---; chown 999:1000 /p/f; su valkey -s /bin/sh -c "cat /p/f" 2>&1' 2>&1)"
printf '%s' "$pp" | head -n 1 | grep -qi 'denied' && printf '%s' "$pp" | tail -n 1 | grep -q secretdata && ok "0600 file owned by another uid is unreadable for 999 (control: readable when owned by 999)" || bad "permission probe: $pp"

vq() { local a; for a in "$@"; do printf '"%s" ' "$(printf '%s' "$a" | sed 's/[\\"]/\\&/g')"; done; printf '\n'; } # valkey-cli double-quoted tokens
authl() { printf 'AUTH %s %s\n' "$1" "$(cat "$2")"; } # the credential rides on the client's STDIN (printf is a builtin: no argv, no environment)
dropok() { awk 'NR==1 && $0=="OK" {next} {print; fflush()}'; }
vc() { # vc <user> <valkey-cli words...>  (TLS, verified against the test CA; AUTH on stdin)
  local u="$1"; shift
  { authl "$u" "$S/redis/secrets/${u}_password"; vq "$@"; } |
    docker exec -i "$CT" valkey-cli --tls --cacert /run/secrets/tls_ca -h localhost 2>&1 | dropok
}
expect() { # expect <label> <pattern> <output>
  if printf '%s' "$3" | grep -qE "$2"; then ok "$1"; else bad "$1 (wanted /$2/, got: $(printf '%s' "$3" | head -c 120))"; fi
}
refuse() { # refuse <label> <output>  : output must NOT contain PONG
  if printf '%s' "$2" | grep -q PONG; then bad "$1 (answered PONG)"; else ok "$1"; fi
}

DC config -q && ok "compose config (cache)" || bad "compose config (cache)"
DC -f compose.yml -f compose.durable.yml -f compose.observability.yml config -q && ok "compose config (all overlays)" || bad "compose config (all overlays)"
DC -f compose.yml -f compose.observability.yml up -d --wait --wait-timeout 60 >/dev/null 2>&1 \
  && ok "stack healthy (valkey + exporter)" || { bad "stack did not become healthy"; DC logs --tail 15 2>&1 | tail -n 20; exit 1; }

# 1. effective configuration
n=0; while IFS= read -r line; do
  case "$line" in ''|'#'*) continue;; esac
  key="${line%% *}"; want="${line#* }"; [ "$want" = "$line" ] && want=""
  got="$(vc admin CONFIG GET "$key" | sed -n 2p)"
  n=$((n+1))
  [ "$got" = "$want" ] || bad "CONFIG GET $key = '$got', declared '$want'"
done < "$U/conf/expected-config.txt"
ok "CONFIG GET compared with $n declared values (mismatches are listed as FAIL above)"
expect "ACL LIST shows default user off" '^user default off' "$(vc admin ACL LIST)"
[ "$(docker inspect -f '{{.Config.User}} {{.HostConfig.ReadonlyRootfs}}' "$CT")" = "$CACHE_UID:$CACHE_GID true" ] && [ "$CACHE_UID" != 0 ] && ok "valkey runs non-root, read-only rootfs" || bad "valkey user/rootfs"

# 2. ACL matrix
expect "default user refused (no credentials -> NOAUTH)" 'NOAUTH' "$(docker exec "$CT" valkey-cli --tls --cacert /run/secrets/tls_ca -h localhost GET app:x)"
expect "app: SET with TTL in own namespace works" '^OK' "$(vc app SET app:k1 v1 EX 60)"
expect "app: GET works" '^v1' "$(vc app GET app:k1)"
# control: the same enumeration works for admin (so the app NOPERM below is the ACL, not a typo)
vc admin SET other:k2 v >/dev/null
expect "control: admin SCAN lists other:* keys" 'other:k2' "$(vc admin SCAN 0 MATCH 'other:*' COUNT 100)"
expect "control: admin KEYS works" 'other:k2' "$(vc admin KEYS 'other:*')"
expect "control: admin DBSIZE works" '^[0-9]+' "$(vc admin DBSIZE)"
expect "app: UNLINK works" '^1' "$(vc app UNLINK app:k1)"
# DEBUG is refused twice over: enable-debug-command no answers "DEBUG command not allowed"
# before the ACL is consulted, and the ACL (-@dangerous) would answer NOPERM. Either proves it.
for c in "FLUSHALL" "FLUSHDB" "KEYS app:*" "CONFIG GET maxmemory" "DEBUG SLEEP 0" "SHUTDOWN NOSAVE" "SET other:k1 v" "SCAN 0 MATCH other:* COUNT 100" "RANDOMKEY" "DBSIZE" "EVAL return\ 1 0" "EVALSHA 0000000000000000000000000000000000000000 0" "FUNCTION LIST" "FUNCTION LOAD x" "FCALL_RO x 0" "FCALL other_function 0"; do
  pat='NOPERM'; case "$c" in DEBUG*) pat='NOPERM|DEBUG command not allowed';; esac
  read -ra cmd <<<"$c"
  expect "app: $c -> refused" "$pat" "$(vc app ${cmd[@]+"${cmd[@]}"})"
done
# CLIENT TRACKING must not leak other services' key names. CONTROL: admin, same probe, DOES receive the invalidation.
vcs() { local u="$1"; shift; { authl "$u" "$S/redis/secrets/${u}_password"; printf '%s\n' "$@"; } | docker exec -i "$CT" valkey-cli --tls --cacert /run/secrets/tls_ca -h localhost 2>&1 | dropok; }
track_probe() { # track_probe <user>: a RESP2 subscriber (admin) on __redis__:invalidate, then <user> registers BCAST tracking
  # on other: redirected to it and writes other:inv-<user>; prints what the subscriber saw
  local u="$1" out="$S/sub-$1.txt" id
  : > "$out"
  ( authl admin "$S/redis/secrets/admin_password"; printf 'CLIENT ID\nSUBSCRIBE __redis__:invalidate\n'; sleep 6 ) | docker exec -i "$CT" valkey-cli --tls --cacert /run/secrets/tls_ca -h localhost 2>&1 | dropok > "$out" &
  local spid=$!
  sleep 2; id="$(head -n 1 "$out" | tr -dc 0-9)"
  TRACK_REPLY="$(vcs "$u" "CLIENT TRACKING on BCAST PREFIX other: REDIRECT $id" "SET other:inv-$u 1" PING)"
  printf "%s\n" "$TRACK_REPLY" > "$S/reply-$u.txt"; wait "$spid"
  cat "$out"
}
inv_admin="$(track_probe admin)"
expect "control: admin CLIENT TRACKING redirected to a subscriber DOES deliver an invalidation naming other:inv-admin" 'other:inv-admin' "$inv_admin"
inv_app="$(track_probe app)"
expect "app: CLIENT TRACKING -> NOPERM" 'NOPERM' "$(cat "$S/reply-app.txt")"
printf '%s' "$inv_app" | grep -q 'other:inv' && bad "app caused an invalidation naming other:*" || ok "app: no invalidation naming other:* reaches the subscriber"
expect "app: CLIENT CACHING -> NOPERM" 'NOPERM' "$(vc app CLIENT CACHING yes)"
expect "monitor: SET refused (read-only user)" 'NOPERM' "$(vc monitor SET app:k1 v)"
expect "admin: DEBUG refused (-debug and enable-debug-command no)" 'NOPERM|not allowed|unknown|ERR' "$(vc admin DEBUG SLEEP 0)"

# 3. TLS only
expect "control: TLS client with the trusted CA gets PONG" 'PONG' "$(vc admin PING)"
refuse "plaintext client gets no PONG" "$(docker exec "$CT" valkey-cli -h localhost -p 6379 PING 2>&1)"
refuse "client with an untrusted CA gets no PONG" "$(docker exec "$CT" valkey-cli --tls --cacert /etc/hostname -h localhost PING 2>&1)"

# 4. eviction under maxmemory (runtime CONFIG SET to 32 MiB keeps the test fast), then restart
vc admin CONFIG SET maxmemory 33554432 >/dev/null
fill() { # fill <count> : SET app:f<i> <1000 bytes> as the app user through RESP --pipe
  authl app "$S/redis/secrets/app_password" | docker exec -i "$CT" sh -c \
    "read -r c; { printf '%s\\r\\n' \"\$c\"; awk -v n=$1 'BEGIN{v=sprintf(\"%1000s\",\"x\"); for(i=0;i<n;i++){k=\"app:f\" i; printf \"*3\\r\\n\$3\\r\\nSET\\r\\n\$%d\\r\\n%s\\r\\n\$1000\\r\\n%s\\r\\n\", length(k), k, v}}'; } | valkey-cli --tls --cacert /run/secrets/tls_ca -h localhost --pipe" 2>&1
}
out="$(fill 60000)"
expect "cache fill: pipe finished" 'errors: 0' "$out"
ev="$(vc admin INFO stats | tr -d '\r' | sed -n 's/^evicted_keys://p')"
keys="$(vc admin DBSIZE)"
{ [ "${ev:-0}" -gt 0 ] && [ "${keys:-60000}" -lt 60000 ]; } && ok "allkeys-lfu evicted under maxmemory (evicted_keys=$ev, dbsize=$keys of 60000)" || bad "no eviction (evicted_keys=$ev dbsize=$keys)"
vc app SET app:persist yes >/dev/null
docker restart "$CT" >/dev/null && sleep 3
expect "restart empties the cache (no persistence)" '^0$' "$(vc admin DBSIZE)"

# 5. exporter scrape
vc admin ACL LOG RESET >/dev/null
sleep 2
docker exec "$EX" wget -qO- http://localhost:9121/metrics > "$S/scrape.txt" 2>/dev/null
grep -q '^redis_up 1' "$S/scrape.txt" && ok "scrape: redis_up 1" || bad "scrape: redis_up is not 1"
m=0; while IFS= read -r l; do
  l="${l%%#*}"; l="${l//[[:space:]]/}"; [ -z "$l" ] && continue
  m=$((m+1))
  grep -qE "^${l}(\{| )" "$S/scrape.txt" || bad "scrape lacks required metric $l"
done < "$U/observability/required-metrics.txt"
ok "scrape compared with $m required metrics (absent ones are listed as FAIL above)"
# the log was reset before the scrape, so any `monitor` entry is the exporter being denied
aclog="$(vc admin ACL LOG | tr -d '\r')"
mon="$(printf '%s\n' "$aclog" | grep -A1 '^username$' | grep -c '^monitor$' || true)"
[ "${mon:-0}" = 0 ] && ok "monitor user produced no ACL denial during a scrape" || bad "monitor denied $mon time(s) during a scrape: $(printf '%s\n' "$aclog" | grep -A1 '^object$' | grep -v -e '^object$' -e '^--$' | tr '\n' ' ')"

# 6. durable overlay
DC -f compose.yml -f compose.durable.yml -f compose.observability.yml up --no-start valkey >/dev/null 2>&1
docker run --rm --user 0 --entrypoint chown -v "${P}_valkeydata:/data" "$VIMG" "$CACHE_UID:$CACHE_GID" /data >/dev/null 2>&1
DC -f compose.yml -f compose.durable.yml -f compose.observability.yml up -d --wait --wait-timeout 60 >/dev/null 2>&1 \
  && ok "durable overlay healthy" || bad "durable overlay not healthy"
expect "durable: appendonly yes" '^yes' "$(vc admin CONFIG GET appendonly | sed -n 2p)"
expect "durable: maxmemory-policy noeviction" 'noeviction' "$(vc admin CONFIG GET maxmemory-policy | sed -n 2p)"
vc app SET app:durable kept >/dev/null
docker restart "$CT" >/dev/null && sleep 3
expect "durable: data survives a restart" '^kept' "$(vc app GET app:durable)"
vc admin CONFIG SET maxmemory 8388608 >/dev/null
expect "durable: noeviction answers OOM at maxmemory (negative control)" 'errors: [1-9]' "$(fill 20000)"

# 7. alert rules
RULES="$U/observability/alerts"
docker run --rm --init --cpus 1 --user 1000:1000 --memory 512m --entrypoint promtool -v "$RULES:/r:ro" "$PROM" check rules /r/redis.rules.yml >"$S/p1.txt" 2>&1 && ok "promtool check rules" || { bad "promtool check rules"; tail -n 5 "$S/p1.txt"; }
docker run --rm --init --cpus 1 --user 1000:1000 --memory 512m --entrypoint promtool -v "$RULES:/r:ro" "$PROM" test rules /r/redis.rules.test.yml >"$S/p2.txt" 2>&1 && ok "promtool test rules" || { bad "promtool test rules"; tail -n 8 "$S/p2.txt"; }

echo "cache-live: PASS $pass FAIL $fail"
[ "$fail" = 0 ]
