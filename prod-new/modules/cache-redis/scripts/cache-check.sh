#!/usr/bin/env bash
# cache-check.sh - STATIC invariants of the cache-redis module. Hermetic: no docker, no
# network, a few seconds. Usage: cache-check.sh [--manifest] [module-root]   (default: the parent of scripts/)
# Output: `FAIL <TAG>: ...` per violation, `WARN <TAG>: ...`, last line `cache-check: OK|FAIL n`.
# Env: CACHE_CHECK_ONLY=<section> runs one section (selftest speed); CACHE_CHECK_NOW=YYYY-MM-DD overrides today (selftest only).
# The runtime proof of the same settings is scripts/cache-live.sh.
set -u
MANIFEST=""; DIR=""
for a in "$@"; do if [ "$a" = "--manifest" ]; then MANIFEST=1; else DIR=$a; fi; done   # --manifest: module tree only (the assembler never places module.json)
ROOT="${DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
U="$ROOT/redis"
NOW="${CACHE_CHECK_NOW:-$(date -u +%F)}"
fails=0
fail() { fails=$((fails+1)); echo "FAIL $1: $2"; }
warn() { echo "WARN $1: $2"; }
need() { [ -f "$1" ] || { fail FILE "missing $1"; return 1; }; }
want() { [ -z "${CACHE_CHECK_ONLY:-}" ] || [ "$CACHE_CHECK_ONLY" = "$1" ]; }   # selftest runs one section per mutant
case "${CACHE_CHECK_ONLY:-}" in ''|manifest|pin|conf|acl|func|compose|durable|exporter|obs|sec|docs|streams|cred) ;; *) echo "cache-check: unknown CACHE_CHECK_ONLY='$CACHE_CHECK_ONLY' (a typo would run zero rules and pass)"; exit 2;; esac
days() { local y=${1:0:4} m=$((10#${1:5:2})) d=$((10#${1:8:2})); if [ "$m" -le 2 ]; then y=$((y-1)); m=$((m+12)); fi; echo $(( 365*y + y/4 - y/100 + y/400 + (153*(m-3)+2)/5 + d )); }
_lf=""; _lc=""
lockv() { local l; [ "$_lf" = "$1" ] || { _lf="$1"; _lc="$(cat "$1")"; }
  while IFS= read -r l; do case "$l" in "$2 ="*|"$2="*) l="${l#*=}"; l="${l# }"; echo "${l%"${l##*[![:space:]]}"}"; return;; esac; done <<< "$_lc"; }
active() { sed 's/[[:space:]]*#.*$//; s/[[:space:]]*$//' "$1" | grep -v '^$'; }   # directives without comments
# the two refusals EVERY ACL template here shares (the cache users and the streams users): ONE implementation.
# A selector `(...)` is a second permission set the rules below would not read; a quote may be stripped by the ACL-file
# parser, so the rules would check a different token than the server loads.
acl_token_lint() { # acl_token_lint <tag prefix> <user> <tokens...>
  local pre="$1" u="$2" t; shift 2
  for t in "$@"; do case "$t" in *'('*|*')'*) fail "${pre}ACL-SELECTOR" "user $u carries the selector token '$t': a selector is a second permission set this module neither uses nor checks (it would bypass every rule below)";; esac; done
  for t in "$@"; do case "$t" in *\"*|*\'*) fail "${pre}ACL-QUOTE" "user $u carries the quoted token $t: the ACL file parser may strip the quotes, so every rule here would be checking a different token than the server loads";; esac; done
}

for f in redis/image.lock redis/observability/image.lock redis/compose.yml redis/compose.durable.yml \
         redis/compose.observability.yml redis/conf/valkey.conf redis/conf/expected-config.txt redis/conf/users.acl.example \
         redis/observability/required-metrics.txt redis/observability/exporter-allowlist.txt redis/observability/RUNBOOK.md \
         redis/observability/alerts/redis.rules.yml redis/observability/alerts/redis.rules.test.yml redis/README.md redis/Makefile \
         redis/secrets/.gitignore redis/conf/functions/cacheguards.lua redis/bootstrap/load-functions.sh redis/bootstrap/gen-acl.sh redis/CLIENT.md; do need "$ROOT/$f" || exit_missing=1; done
[ -z "$MANIFEST" ] || need "$ROOT/module.json" || exit_missing=1
if [ -f "$ROOT/repo.yaml" ]; then   # an assembled monorepo: its units list (flow or block entries) must carry this unit
  ru_rc=0; ru_err=$(python3 -I -B "$(dirname "$0")/repo_units.py" "$ROOT/repo.yaml" id=redis kind=cache language=redis path=redis 2>&1) || ru_rc=$?
  case "$ru_rc" in 0) ;; 1) fail REPO-YAML 'repo.yaml has no unit cache/redis path redis' ;; *) fail REPO-YAML "repo.yaml refused: $ru_err" ;; esac
fi
[ "${exit_missing:-0}" = 1 ] && { echo "cache-check: FAIL $fails"; exit 1; }

# --- MANIFEST
if want manifest && [ -n "$MANIFEST" ]; then
grep -q '"unit_kind": "cache"' "$ROOT/module.json" || fail MANIFEST 'module.json unit_kind is not "cache"'
grep -q '"kind": "cache"' "$ROOT/module.json" && grep -q '"language": "redis"' "$ROOT/module.json" && grep -q '"path": "redis"' "$ROOT/module.json" \
  || fail MANIFEST 'module.json unit must be kind cache, language redis, path redis'

fi
# --- PIN: both locks
if want pin; then
check_lock() { # check_lock <file> <prefix...>
  local lock="$1"; shift
  local ver age p tag dg idx plat
  ver="$(lockv "$lock" verified_utc)"
  if ! [[ "$ver" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then fail PIN-VERIFIED "$lock: verified_utc missing or not YYYY-MM-DD"; return; fi
  age=$(( $(days "$NOW") - $(days "$ver") ))
  [ "$age" -gt 365 ] && fail PIN-STALE "$lock: verified_utc $ver is $age days old (limit 365)"
  [ "$age" -gt 180 ] && [ "$age" -le 365 ] && warn PIN-STALE "$lock: verified_utc $ver is $age days old (re-verify at 180)"
  for p in "$@"; do
    tag="$(lockv "$lock" "$p.tag")"; dg="$(lockv "$lock" "$p.digest")"
    if [ -z "$tag" ] || [ "$tag" = latest ] || [[ "$tag" == *latest* ]]; then fail PIN-LATEST "$lock: $p.tag is empty or latest"; fi
    if ! [[ "$dg" =~ ^sha256:[0-9a-f]{64}$ ]]; then fail PIN-DIGEST "$lock: $p.digest is not sha256:<64 hex>"; continue; fi
    [ "$p" = prometheus ] && continue
    for plat in linux/amd64 linux/arm64; do
      idx="$(lockv "$lock" "$p.digest.$plat")"
      [[ "$idx" =~ ^sha256:[0-9a-f]{64}$ ]] || fail PIN-PLATFORM "$lock: $p.digest.$plat missing"
      [ "$idx" = "$dg" ] && fail PIN-INDEX "$lock: $p.digest equals the $plat digest: pin the multi-arch INDEX digest"
    done
    rel="$(lockv "$lock" "$p.released_utc")"
    if [[ "$rel" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
      [ $(( $(days "$ver") - $(days "$rel") )) -lt 7 ] && fail PIN-AGE "$lock: $p released $rel, verified $ver: under the 7-day minimum release age"
    else fail PIN-AGE "$lock: $p.released_utc missing"; fi
  done
}
check_lock "$U/image.lock" valkey
check_lock "$U/observability/image.lock" exporter prometheus
want_ref() { echo "$(lockv "$1" "$2.image"):$(lockv "$1" "$2.tag")@$(lockv "$1" "$2.digest")"; }
refs() { grep -E '^[[:space:]]*image:' "$1" | sed 's/^[[:space:]]*image:[[:space:]]*//'; }
[ "$(refs "$U/compose.yml" | sort -u)" = "$(want_ref "$U/image.lock" valkey)" ] || fail PIN-COMPOSE "compose.yml image is not $(want_ref "$U/image.lock" valkey)"
[ "$(refs "$U/compose.observability.yml")" = "$(want_ref "$U/observability/image.lock" exporter)" ] || fail PIN-EXPORTER "compose.observability.yml image is not the one in observability/image.lock"
grep -qE '^valkey\.version *= *[0-9]+\.[0-9]+\.[0-9]+$' "$U/image.lock" || fail PIN-VERSION "image.lock valkey.version is not an exact x.y.z"

fi
# --- CONF
if want conf; then
C="$U/conf/valkey.conf"
norm() { active "$1" | tr -d '"'; }
nc="$(norm "$C")"
cval() { printf '%s\n' "$nc" | grep -E "^$1( |$)" | head -1 | sed "s/^$1 *//"; }
[ "$(cval port)" = 0 ] || fail CONF-TLS 'valkey.conf must set `port 0` (TLS only)'
for k in tls-port tls-cert-file tls-key-file tls-ca-cert-file; do [ -n "$(cval $k)" ] || fail CONF-TLS "valkey.conf lacks $k"; done
case "$(cval tls-protocols)" in *TLSv1.0*|*TLSv1.1*|'') fail CONF-TLS 'tls-protocols must be set and not allow TLSv1.0/1.1';; esac
[ "$(cval protected-mode)" = yes ] || fail CONF-PROTECTED 'protected-mode must be yes'
[ -n "$(cval aclfile)" ] || fail CONF-ACLFILE 'valkey.conf lacks aclfile'
for k in enable-debug-command enable-protected-configs enable-module-command; do [ "$(cval $k)" = no ] || fail CONF-DANGER "$k must be no"; done
mm="$(cval maxmemory)"
{ [[ "$mm" =~ ^[0-9]+$ ]] && [ "$mm" -gt 0 ]; } || fail CONF-MAXMEMORY "maxmemory must be a positive byte count, got '$mm'"
case "$(cval maxmemory-policy)" in allkeys-lfu|allkeys-lru) ;; *) fail CONF-POLICY "cache profile needs allkeys-lfu or allkeys-lru, got '$(cval maxmemory-policy)'";; esac
[ "$(cval save)" = "" ] && printf '%s\n' "$nc" | grep -qE '^save( |$)' || fail CONF-PERSIST 'cache profile needs `save ""`'
[ "$(cval appendonly)" = no ] || fail CONF-PERSIST 'cache profile needs appendonly no'
printf '%s\n' "$nc" | grep -qE '^(requirepass|masterauth|masteruser|rename-command|user) ' && fail CONF-AUTH 'valkey.conf must not carry requirepass/masterauth/rename-command/user: users live in the ACL file, dangerous commands are denied by ACL'
# declared values == conf (trailing blanks ignored)
while IFS= read -r line; do
  case "$line" in ''|'#'*) continue;; esac
  l="$(printf '%s' "$line" | sed 's/[[:space:]]*$//')"
  printf '%s\n' "$nc" | sed 's/[[:space:]]*$//' | grep -qxF -- "$l" || fail CONF-EXPECTED "expected-config.txt line '$l' is not in valkey.conf"
done < "$U/conf/expected-config.txt"

fi
# --- ACL template
FUNCS="fill_if_lease put_if_newer"   # the shipped guarded operations: conf/functions/cacheguards.lua registers exactly these
if want acl; then
A0="$U/conf/users.acl.example"
# Valkey parses ACL tokens case-insensitively: check a lowercased copy (key-pattern case does not matter to the rules)
A="$(mktemp "${TMPDIR:-/tmp}/cache-check.XXXXXX")"; tr 'A-Z' 'a-z' < "$A0" > "$A"
grep -qE '^user default off( |$)' "$A" || fail ACL-DEFAULT 'users.acl.example must contain `user default off`'
dl="$(grep '^user default ' "$A" | head -1)"
for t in ${dl#user default }; do case "$t" in off|resetkeys|resetchannels|-@all) ;; *) fail ACL-DEFAULT "default user carries '$t': it must be off with no grants";; esac; done
grep -E '^user ' "$A" | grep -qE '(^| )(nopass|>)' && fail ACL-NOPASS 'ACL users must carry a #sha256 hash: no nopass, no >plaintext'
# effective rule order per user: an ALLOWLIST of key patterns, no category grant after -@dangerous,
# no scripting, and no key-enumeration command for a service user
while read -r _ uname urest; do
  case "$uname" in default|admin) continue;; esac
  acl_token_lint "" "$uname" $urest
  if [ "$uname" = loader ]; then   # the function loader: exactly these tokens, no key, no category, no data command
    for t in $urest; do case "$t" in on|'#'*|resetkeys|resetchannels|-@all|+function\|load|+function\|list|+ping) ;; *) fail ACL-LOADER "user loader carries '$t': it may only FUNCTION LOAD / LIST (and PING)";; esac; done
    case " $urest " in *" resetkeys "*) ;; *) fail ACL-LOADER 'user loader must carry resetkeys (no key access)';; esac
    case " $urest " in *" +function|load "*) ;; *) fail ACL-LOADER 'user loader cannot FUNCTION LOAD: the guard library would never be reloaded';; esac
    continue
  fi
  dd=0; keys=""; tr=0; cc=0; fc=""
  for t in $urest; do
    case "$t" in
      -@dangerous) dd=1;;
      +fcall\|*) if [ "$uname" = monitor ]; then fail ACL-DANGEROUS "user $uname is granted $t"; else fc="$fc ${t#+fcall|}"; fi;;
      +fcall) fail ACL-FCALL "user $uname is granted bare +fcall: it would call every function an admin ever loads; grant +fcall|<name> per shipped function";;
      +@all|allcommands|+@dangerous|+@admin|+@scripting|+eval*|+script*|+function*|+fcall_ro*|+flush*|+debug|+shutdown|+keys|+config\|set|+replicaof|+module*) fail ACL-DANGEROUS "user $uname is granted $t";;
    esac
    if [ "$dd" = 1 ]; then case "$t" in +@*) fail ACL-DANGEROUS "user $uname: category grant $t after -@dangerous overrides it";; esac; fi
    case "$t" in
      '~'*|'%'*|allkeys) keys="$keys $t";;
      '&'*|allchannels) fail ACL-NAMESPACE "user $uname has channel access $t";;
    esac
    case "$t" in -@all) tr=0; cc=0;; +@connection|+@all|+@slow|+client|+client\|tracking) tr=1;; -client|-client\|tracking) tr=0;; esac
    case "$t" in +@connection|+@all|+@slow|+client|+client\|caching) cc=1;; -client|-client\|caching) cc=0;; esac
    case "$t" in +@pubsub|+subscribe|+psubscribe|+ssubscribe|+publish|+spublish) fail ACL-PUBSUB "user $uname is granted $t (pub/sub is not part of a cache role)";; esac
    if [ "$uname" != monitor ]; then case "$t" in +@keyspace|+@read|+@write|+scan|+randomkey|+dbsize|+@slow|+@fast) fail ACL-KEYSPACE "service user $uname is granted $t: it enumerates other services' keys";; esac; fi
  done
  if [ "$uname" != monitor ]; then
    for fn in $FUNCS; do case " $fc " in *" $fn "*) ;; *) fail ACL-FCALL "user $uname lacks +fcall|$fn: the shipped guarded operation could not be called";; esac; done
    for fn in $fc; do case " $FUNCS " in *" $fn "*) ;; *) fail ACL-FCALL "user $uname may call $fn, which is not a shipped function";; esac; done
  fi
  [ "$tr" = 0 ] || fail ACL-TRACKING "user $uname can CLIENT TRACKING (invalidations name other services' keys): add -client|tracking after the grants"
  [ "$cc" = 0 ] || fail ACL-TRACKING "user $uname can CLIENT CACHING: add -client|caching after the grants"
  [ "$dd" = 1 ] || fail ACL-DANGEROUS "user $uname lacks -@dangerous"
  if [ "$uname" = monitor ]; then [ "${keys# }" = '%r~*' ] || fail ACL-NAMESPACE "monitor key patterns must be exactly %R~*, got '${keys# }'"
  else [ "${keys# }" = "~$uname:*" ] || fail ACL-NAMESPACE "user $uname key patterns must be exactly ~$uname:*, got '${keys# }'"; fi
done < <(grep '^user ' "$A")
grep -E '^user ' "$A" | grep -vE '^user default ' | grep -qvE ' on ' && fail ACL-ON 'a named user is not `on`'
grep -q '^user monitor ' "$A" && grep '^user monitor ' "$A" | grep -qE ' \+@all( |$)| ~\*( |$)' && fail ACL-MONITOR 'monitor must be read-only (%R~*) and not +@all'
grep -qE '^user loader ' "$A" || fail ACL-LOADER 'users.acl.example has no `loader` user: nothing could load the guard functions'
grep -qE 'for u in [a-z ]*loader' "$U/bootstrap/gen-acl.sh" || fail ACL-LOADER 'gen-acl.sh does not render the loader password hash'
rm -f "$A"

fi
# --- the shipped functions: what the app role may call
if want func; then
L="$U/conf/functions/cacheguards.lua"
lact="$(sed 's/--.*$//' "$L")"
[ "$(head -n 1 "$L")" = '#!lua name=cacheguards' ] || fail FUNC-MISSING 'cacheguards.lua must start with #!lua name=cacheguards'
for fn in $FUNCS; do
  printf '%s\n' "$lact" | grep -qE "redis\.register_function\('$fn'," || fail FUNC-MISSING "cacheguards.lua does not register $fn: the ACL grants a call that would fail"
done
while IFS= read -r rf; do
  case " $FUNCS " in *" $rf "*) ;; *) fail FUNC-MISSING "cacheguards.lua registers $rf, which the ACL and the check do not know";; esac
done < <(printf '%s\n' "$lact" | grep -oE "redis\.register_function\('[a-z_]+'" | sed "s/.*('//; s/'//")
for c in $(printf '%s\n' "$lact" | grep -oE 'redis\.p?call[[:space:]]*[(]?[^,)]*' | sed -E 's/^redis\.p?call[[:space:]]*[(]?//; s/[[:space:]]//g; s/"/'"'"'/g'); do
  case "$c" in "'GET'"|"'SET'"|"'DEL'"|"'HGET'"|"'HSET'"|"'PEXPIRE'") ;; *) fail FUNC-CMD "cacheguards.lua runs $c: only GET SET DEL HGET HSET PEXPIRE with a literal name are allowed";; esac
done
printf '%s\n' "$lact" | grep -E "redis\.p?call[[:space:]]*[(]?[[:space:]]*['\"]SET['\"]" | grep -qvE "['\"]PX['\"]" && fail FUNC-TTL 'a SET in cacheguards.lua carries no PX: every filled key needs a TTL'
printf '%s\n' "$lact" | grep -qE "redis\.call[[:space:]]*[(]?[[:space:]]*['\"]PEXPIRE['\"]" || fail FUNC-TTL 'put_if_newer never sets a TTL (PEXPIRE)'
printf '%s\n' "$lact" | grep -qE 'loadstring|dofile|setfenv|getfenv|require|os\.|io\.' && fail FUNC-CMD 'cacheguards.lua uses a dynamic-code or system facility'

fi
# --- compose hardening
if want compose; then
for f in compose.yml compose.observability.yml; do
  F="$U/$f"
  ns="$(grep -cE '^[[:space:]]+image:' "$F")"   # every service of the file carries each hardening line, not just one of them
  [ "$(grep -cE '^[[:space:]]+read_only: true' "$F")" = "$ns" ] || fail COMPOSE-HARDEN "$f: read_only: true missing on a service"
  [ "$(grep -cE 'cap_drop: \[ALL\]' "$F")" = "$ns" ] || fail COMPOSE-HARDEN "$f: cap_drop [ALL] missing on a service"
  [ "$(grep -c 'no-new-privileges:true' "$F")" = "$ns" ] || fail COMPOSE-HARDEN "$f: no-new-privileges missing on a service"
  grep -qE '^[[:space:]]+healthcheck:' "$F" || fail COMPOSE-HARDEN "$f: healthcheck missing"
  [ "$(grep -cE '^[[:space:]]+mem_limit:' "$F")" = "$ns" ] || fail COMPOSE-HARDEN "$f: mem_limit missing on a service"
  [ "$(grep -cE '^[[:space:]]+user: "([0-9]+|\$\{[A-Z_]+:-[0-9]+\}):([0-9]+|\$\{[A-Z_]+:-[0-9]+\})"' "$F")" = "$ns" ] && ! grep -qE '^[[:space:]]+user: "0:' "$F" || fail COMPOSE-HARDEN "$f: every service must run as a non-root numeric user"
done
for f in compose.yml compose.durable.yml compose.observability.yml; do
  grep -qE '^[[:space:]]*ports:' "$U/$f" && fail COMPOSE-PORTS "$f publishes ports: the cache is reachable only on the compose network"
  grep -qE '^[[:space:]]*(environment|env_file):' "$U/$f" && fail COMPOSE-ENV "$f has environment/env_file: secrets are files, never environment"
  grep -qE 'privileged: *true|network_mode: *host|pid: *host' "$U/$f" && fail COMPOSE-HARDEN "$f: privileged/host namespace"
done
grep -qE '^[[:space:]]+secrets:' "$U/compose.yml" || fail COMPOSE-SECRETS 'compose.yml mounts no secrets'
grep -qE '^  functions:' "$U/compose.yml" && grep -q 'load-functions.sh' "$U/compose.yml" && grep -q 'cacheguards.lua' "$U/compose.yml" && grep -q 'loader_password' "$U/compose.yml" || fail COMPOSE-FUNCTIONS 'compose.yml lacks the `functions` service that loads cacheguards.lua as the loader user'
grep -q 'users_acl' "$U/compose.yml" || fail COMPOSE-SECRETS 'compose.yml does not mount the ACL file as a secret'
fi
# --- durable overlay
if want durable; then
D="$U/compose.durable.yml"
dact="$(active "$D")"
printf '%s\n' "$dact" | grep -qE -- '^[[:space:]]*- "?yes"?$' && printf '%s\n' "$dact" | grep -q -- '--appendonly' || fail DURABLE 'compose.durable.yml must turn AOF on (--appendonly yes)'
printf '%s\n' "$dact" | grep -q -- '--maxmemory-policy' && printf '%s\n' "$dact" | grep -qE -- '^[[:space:]]*- noeviction$' || fail DURABLE 'compose.durable.yml must use noeviction'
fi
# --- exporter
if want exporter; then
E="$U/compose.observability.yml"
grep -q 'rediss://' "$E" || fail EXPORTER-TLS 'exporter must connect with rediss://'
grep -q -- '--tls-ca-cert-file' "$E" || fail EXPORTER-TLS 'exporter must verify the server certificate (--tls-ca-cert-file)'
while IFS= read -r line; do
  case "$line" in ''|'#'*) continue;; esac
  re="$(printf '%s' "$line" | sed -E 's/^deny +//; s/ +#.*$//')"
  grep -qE -- "$re" <(active "$E") && fail EXPORTER-DENY "compose.observability.yml matches the denied pattern /$re/"
done < "$U/observability/exporter-allowlist.txt"
grep -qE '^deny --skip-tls-verification' "$U/observability/exporter-allowlist.txt" || fail EXPORTER-DENY 'exporter-allowlist.txt must deny --skip-tls-verification'

fi
# --- observability parity
if want obs; then
R="$U/observability/alerts/redis.rules.yml"
used="$(grep -vE '^[[:space:]]*#' "$R" | grep -oE 'redis_[a-z_]+' | sort -u)"
req="$(sed 's/[[:space:]]*#.*$//' "$U/observability/required-metrics.txt" | grep -oE '^redis_[a-z_]+' | sort -u)"
for m in $used; do printf '%s\n' "$req" | grep -qx "$m" || fail OBS-METRIC "alert rules use $m which is not in required-metrics.txt"; done
while IFS= read -r line; do
  case "$line" in redis_*) ;; *) continue;; esac
  m="${line%%[[:space:]]*}"
  printf '%s\n' "$used" | grep -qx "$m" || printf '%s' "$line" | grep -q 'dashboard-only' || fail OBS-ORPHAN "$m is required but no alert uses it and the comment lacks dashboard-only"
done < "$U/observability/required-metrics.txt"
for a in $(grep -E '^[[:space:]]+- alert:' "$R" | sed 's/.*alert: *//'); do
  grep -qE "^#+ +$a( |\$)" "$U/observability/RUNBOOK.md" || fail OBS-RUNBOOK "alert $a has no '## $a' section in RUNBOOK.md"
  grep -qE "alertname: $a\$" "$U/observability/alerts/redis.rules.test.yml" || fail OBS-ALERT-TEST "alert $a has no case in redis.rules.test.yml"
  grep -q "runbook_anchor: \"$(printf '%s' "$a" | tr A-Z a-z)\"" "$R" || fail OBS-RUNBOOK "alert $a lacks runbook_anchor"
done
for a in CacheDown CacheEvictions CacheHitRatioLow CacheMemoryNearMax CacheClientsNearMax CacheRejectedConnections; do
  grep -qE "alert: $a\$" "$R" || fail OBS-ALERT "required alert $a is missing"
done

fi
# --- secrets in the tree
if want sec; then
T="$U/bootstrap/tls-init.sh"
for w in 'CA:TRUE' 'keyCertSign' 'CA:FALSE' 'serverAuth' 'x509_strict'; do grep -q -- "$w" "$T" || fail SEC-TLS "tls-init.sh lacks $w (strict X509 clients need a real CA and a serverAuth leaf)"; done
while IFS= read -r f; do
  case "$f" in */.gitignore|*.example) ;; *) fail SEC-TREE "non-example file in redis/secrets: ${f#$ROOT/}";; esac
done < <(find "$U/secrets" -type f)
grep -q '^\*$' "$U/secrets/.gitignore" || fail SEC-GITIGNORE 'redis/secrets/.gitignore must ignore *'
grep -rIl -e 'BEGIN [A-Z ]*PRIVATE KEY' "$ROOT" >/dev/null 2>&1 && fail SEC-KEY "a PRIVATE KEY block is in the tree: $(grep -rIl -e 'BEGIN [A-Z ]*PRIVATE KEY' "$ROOT" | head -1)"
[ -d "$U/tls" ] && fail SEC-TREE 'redis/tls directory in the tree'
for ex in "$U"/secrets/*.example; do grep -qE '^[0-9a-f]{40,}$' "$ex" && fail SEC-TREE "$ex looks like a real secret"; done

fi
# --- credentials never ride an environment or an argv (any process listing, /proc/<pid>/environ of the same uid and
# `docker inspect` show them). valkey-cli has no credential file: the password goes to its STDIN as an AUTH line.
# Exempt, by exact path + exact form: the redis_exporter wrapper, whose single-target /metrics ignores a password file
# (observed, see compose.observability.yml), so it reads the secret FILE into the exporter's own environment.
if want cred; then
CRED_BAD='(VALKEYCLI_AUTH|REDISCLI_AUTH|REDIS_PASSWORD|VALKEY_PASSWORD)|(valkey|redis)-cli[^|;&]*[[:space:]](-a|--pass|-u)[[:space:]]|docker[[:space:]]+(exec|run)[^|;&]*[[:space:]]-e[[:space:]]+[A-Za-z_]*(PASS|AUTH|SECRET|TOKEN|KEY)'
CRED_EXEMPT='REDIS_PASSWORD="\$\$\(cat /run/secrets/monitor_password\)";'
CRED_EXEMPT_FILES=" redis/compose.observability.yml redis/streams/compose.streams-observability.yml "
while IFS= read -r hit; do
  rel="${hit%%:*}"; rel="${rel#$ROOT/}"; body="${hit#*:}"; body="${body#*:}"
  case "$CRED_EXEMPT_FILES" in *" $rel "*) printf '%s' "$body" | grep -qE "^[[:space:]]*export $CRED_EXEMPT\$" && continue;; esac
  fail CRED-ENV "${hit%%:*}: a credential in an environment or on an argv (${body:0:60}): send AUTH on the client's stdin"
done < <(grep -rInE --exclude-dir=.git --exclude-dir=tests --exclude=cache-check.sh --exclude='exporter-allowlist.txt' -e "$CRED_BAD" "$U" "$ROOT/scripts" 2>/dev/null)
fi
# --- docs and make
if want docs; then
RD="$U/README.md"
grep -q 'Valkey' "$RD" && grep -q 'BSD' "$RD" && grep -qi 'cache-redis' "$RD" || fail DOC-ENGINE 'README must say the engine is Valkey, why (BSD), and that the module id is cache-redis'
for w in XFetch jitter single-flight cache-aside; do grep -qi -- "$w" "$RD" || fail DOC-PATTERN "README lacks the $w section"; done
grep -qE '^unexport CACHE_CHECK_ONLY' "$U/Makefile" || fail MAKE 'redis/Makefile must unexport CACHE_CHECK_ONLY'
grep -qE '^## Not done' "$RD" || fail DOC-NOTDONE 'README must carry an honest `## Not done` section'
grep -q 'cacheguards' "$RD" && grep -q 'fcall|' "$RD" && grep -q 'CLIENT.md' "$RD" || fail DOC-GUARDS 'README must name cacheguards, the +fcall|<name> grant and CLIENT.md'
grep -qiE 'app. has no MULTI|nothing in the cache-aside patterns needs them|needs neither scripts nor transactions' "$RD" && fail DOC-GUARDS 'README still says the guards need no scripts or transactions: the contracts need an atomic compare'
CL="$U/CLIENT.md"
for ct in aside write_through stampede negative two_tier guards swr read_through ttl_jitter write_behind; do grep -q "cache-patterns/patterns/contracts/$ct.md" "$CL" || fail DOC-CLIENT "CLIENT.md does not link contracts/$ct.md"; done
for w in fill_if_lease put_if_newer TLS timeout 'fail open'; do grep -qi -- "$w" "$CL" || fail DOC-CLIENT "CLIENT.md lacks $w"; done
for t in check-fast verify test; do grep -qE "^$t:" "$U/Makefile" || fail MAKE "redis/Makefile lacks target $t"; done

fi
# --- streams overlay (redis/streams/): the durable work queue
if want streams; then
Z="$U/streams"; zmiss=0
zref() { echo "$(lockv "$1" "$2.image"):$(lockv "$1" "$2.tag")@$(lockv "$1" "$2.digest")"; }
zrefs() { grep -E '^[[:space:]]*image:' "$1" | sed 's/^[[:space:]]*image:[[:space:]]*//' | sort -u; }
for f in compose.streams.yml compose.streams-observability.yml conf/valkey-streams.conf conf/expected-config.txt conf/streams.acl.example bootstrap/gen-streams-acl.sh bootstrap/render-expected-streams.sh observability/expected-streams.txt conf/functions/streamguards.lua \
         client/streamq.py client/live_cases.py client/mutants.py CLIENT.md README.md observability/required-metrics.txt observability/required-metrics-janitor.txt observability/RUNBOOK.md \
         ../observability/alerts/streams.rules.yml ../observability/alerts/streams.rules.test.yml; do
  [ -f "$Z/$f" ] || { fail STREAMS-FILE "missing redis/streams/$f"; zmiss=1; }
done
[ -f "$ROOT/scripts/cache-streams-live.sh" ] || { fail STREAMS-FILE 'missing scripts/cache-streams-live.sh'; zmiss=1; }
if [ "$zmiss" = 0 ]; then
# CACHE_CHECK_TAG=STREAMS-<TAG> (selftest speed, with CACHE_CHECK_ONLY=streams): run only the rule group that can emit that tag; unset = every group.
zb() { [ -z "${CACHE_CHECK_TAG:-}" ] && return 0; local t; for t in "$@"; do case "$CACHE_CHECK_TAG" in "STREAMS-$t"|"STREAMS-$t"-*) return 0;; esac; done; return 1; }
ZR="$U/observability/alerts/streams.rules.yml"; ZC="$Z/client/streamq.py"   # read by more than one group
if zb PIN CONF PERSIST POLICY; then
# pins: the same images as the cache, by the same locks
[ "$(zrefs "$Z/compose.streams.yml")" = "$(zref "$U/image.lock" valkey)" ] || fail STREAMS-PIN "compose.streams.yml image is not $(zref "$U/image.lock" valkey)"
[ "$(zrefs "$Z/compose.streams-observability.yml")" = "$(zref "$U/observability/image.lock" exporter)" ] || fail STREAMS-PIN "compose.streams-observability.yml image is not the exporter in observability/image.lock"
# conf
zn="$(active "$Z/conf/valkey-streams.conf" | tr -d '"')"
zc() { local l; while IFS= read -r l; do case "$l" in "$1") return;; "$1 "*) l="${l#"$1 "}"; echo "${l#"${l%%[![:space:]]*}"}"; return;; esac; done <<< "$zn"; }   # first `key value` line, no forks
[ "$(zc port)" = 0 ] || fail STREAMS-CONF 'valkey-streams.conf must set `port 0` (TLS only)'
for k in tls-port tls-cert-file tls-key-file tls-ca-cert-file aclfile; do [ -n "$(zc $k)" ] || fail STREAMS-CONF "valkey-streams.conf lacks $k"; done
case "$(zc tls-protocols)" in *TLSv1.0*|*TLSv1.1*|'') fail STREAMS-CONF 'tls-protocols must be set and not allow TLSv1.0/1.1';; esac
[ "$(zc protected-mode)" = yes ] || fail STREAMS-CONF 'protected-mode must be yes'
for k in enable-debug-command enable-protected-configs enable-module-command; do [ "$(zc $k)" = no ] || fail STREAMS-CONF "$k must be no"; done
printf '%s\n' "$zn" | grep -qE '^(requirepass|masterauth|masteruser|rename-command|user) ' && fail STREAMS-CONF 'valkey-streams.conf must not carry requirepass/masterauth/rename-command/user: users live in the ACL file'
zm="$(zc maxmemory)"; { [[ "$zm" =~ ^[0-9]+$ ]] && [ "$zm" -gt 0 ]; } || fail STREAMS-CONF "maxmemory must be a positive byte count, got '$zm'"
[ "$(zc maxmemory-policy)" = noeviction ] || fail STREAMS-POLICY "a queue must never evict: maxmemory-policy must be noeviction, got '$(zc maxmemory-policy)'"
[ "$(zc appendonly)" = yes ] || fail STREAMS-PERSIST 'a queue must persist: appendonly must be yes'
case "$(zc appendfsync)" in everysec|always) ;; *) fail STREAMS-PERSIST "appendfsync must be everysec or always, got '$(zc appendfsync)' (no = the OS decides, up to 30 s of loss)";; esac
[ "$(zc aof-load-truncated)" = no ] || fail STREAMS-PERSIST 'aof-load-truncated must be pinned to no: yes starts and drops a truncated tail silently'
[ "$(zc no-appendfsync-on-rewrite)" = no ] || fail STREAMS-PERSIST 'no-appendfsync-on-rewrite must be no (yes widens the loss window to tens of seconds during every rewrite)'
zns=$'\n'; while IFS= read -r l; do zns="$zns${l%"${l##*[![:space:]]}"}"$'\n'; done <<< "$zn"
while IFS= read -r line; do
  case "$line" in ''|'#'*) continue;; esac
  l="${line%"${line##*[![:space:]]}"}"
  case "$zns" in *$'\n'"$l"$'\n'*) ;; *) fail STREAMS-CONF "streams expected-config.txt line '$l' is not in valkey-streams.conf";; esac
done < "$Z/conf/expected-config.txt"
fi   # zb
if zb COMPOSE VOLUME ACLFILE; then
# compose hardening: every service of each file
for f in compose.streams.yml compose.streams-observability.yml; do
  F="$Z/$f"; ns="$(grep -cE '^[[:space:]]+image:' "$F")"
  [ "$(grep -cE '^[[:space:]]+read_only: true' "$F")" = "$ns" ] || fail STREAMS-COMPOSE "$f: read_only: true missing on a service"
  [ "$(grep -cE 'cap_drop: \[ALL\]' "$F")" = "$ns" ] || fail STREAMS-COMPOSE "$f: cap_drop [ALL] missing on a service"
  [ "$(grep -c 'no-new-privileges:true' "$F")" = "$ns" ] || fail STREAMS-COMPOSE "$f: no-new-privileges missing on a service"
  [ "$(grep -cE '^[[:space:]]+healthcheck:' "$F")" = "$ns" ] || fail STREAMS-COMPOSE "$f: healthcheck missing on a service"
  [ "$(grep -cE '^[[:space:]]+mem_limit:' "$F")" = "$ns" ] || fail STREAMS-COMPOSE "$f: mem_limit missing on a service"
  [ "$(grep -cE '^[[:space:]]+pids_limit:' "$F")" = "$ns" ] || fail STREAMS-COMPOSE "$f: pids_limit missing on a service"
  [ "$(grep -cE '^[[:space:]]+user: "([0-9]+|\$\{[A-Z_]+:-[0-9]+\}):([0-9]+|\$\{[A-Z_]+:-[0-9]+\})"' "$F")" = "$ns" ] && ! grep -qE '^[[:space:]]+user: "0:' "$F" || fail STREAMS-COMPOSE "$f: every service must run as a non-root numeric user"
  grep -qE '^[[:space:]]*ports:' "$F" && fail STREAMS-COMPOSE "$f publishes ports: the queue is reachable only on the compose network"
  grep -qE '^[[:space:]]*(environment|env_file):' "$F" && fail STREAMS-COMPOSE "$f has environment/env_file: secrets are files, never environment"
  grep -qE 'privileged: *true|network_mode: *host|pid: *host' "$F" && fail STREAMS-COMPOSE "$f: privileged/host namespace"
done
grep -qE 'type: tmpfs' "$Z/compose.streams.yml" && fail STREAMS-VOLUME 'compose.streams.yml puts a tmpfs on the queue: a restart would empty it'
grep -qE 'type: volume' "$Z/compose.streams.yml" && grep -qE 'target: /data' "$Z/compose.streams.yml" && grep -qE '^  streamsdata:' "$Z/compose.streams.yml" || fail STREAMS-VOLUME 'compose.streams.yml must mount the named volume streamsdata on /data'
grep -qE 'valkeydata' "$Z/compose.streams.yml" && fail STREAMS-VOLUME 'compose.streams.yml shares the cache durable volume valkeydata: the queue needs its own'
grep -qE 'file: \.\./secrets/streams\.acl$' "$Z/compose.streams.yml" || fail STREAMS-ACLFILE 'compose.streams.yml must mount ../secrets/streams.acl (its own ACL file, not the cache users.acl)'
fi   # zb
if zb ACL GENACL; then
# ACL template
za="$(tr 'A-Z' 'a-z' < "$Z/conf/streams.acl.example" | grep '^user ')"
printf '%s\n' "$za" | grep -qE '^user default off( |$)' || fail STREAMS-ACL-DEFAULT 'streams.acl.example must contain `user default off`'
zdl="$(printf '%s\n' "$za" | grep '^user default ' | head -1)"
for t in ${zdl#user default }; do case "$t" in off|resetkeys|resetchannels|-@all) ;; *) fail STREAMS-ACL-DEFAULT "default user carries '$t': it must be off with no grants";; esac; done
zusers="$(printf '%s\n' "$za" | awk '{print $2}' | grep -vx default | sort | tr '\n' ' ')"
[ "$zusers" = 'admin consumer deadletter janitor monitor producer ' ] || fail STREAMS-ACL-USERS "streams ACL users must be exactly producer consumer deadletter janitor monitor admin (got: $zusers)"
zexp_producer='xadd'
zexp_consumer='xack xautoclaim xpending xreadgroup'
zexp_deadletter='xadd'
zexp_janitor='fcall|streamguards_version fcall|sweep_consumer xgroup|delconsumer xinfo|consumers xinfo|groups xinfo|stream xpending xtrim'
zexp_monitor='client|list command|info commandlog|get commandlog|len config|get dbsize info latency|histogram latency|latest select slowlog|get slowlog|len xinfo|consumers xinfo|groups xinfo|stream'
zbase=' ping hello client|setname client|setinfo '
while read -r _ uname urest; do
  case "$uname" in default|admin) continue;; esac
  acl_token_lint STREAMS- "$uname" $urest
  case " $urest " in *' nopass '*|*' >'*) fail STREAMS-ACL-NOPASS "user $uname: no nopass, no >plaintext, a #sha256 hash only";; esac
  case " $urest " in *' on '*) ;; *) fail STREAMS-ACL-ON "user $uname is not on";; esac
  case " $urest " in *' resetchannels '*) ;; *) fail STREAMS-ACL-CHANNEL "user $uname lacks resetchannels";; esac
  keys=""; cmds=""; seen_all=0; ord=0
  for t in $urest; do
    case "$t" in
      '~'*|'%'*|allkeys) keys="$keys $t";;
      '&'*|allchannels) fail STREAMS-ACL-CHANNEL "user $uname has channel access $t";;
      -@all) seen_all=1;;
      +@*|allcommands) fail STREAMS-ACL-CATEGORY "user $uname is granted the category $t: grant single commands after -@all";;
      +*) [ "$seen_all" = 1 ] || ord=1; cmds="$cmds ${t#+}";;
    esac
  done
  [ "$seen_all" = 1 ] || fail STREAMS-ACL-ORDER "user $uname lacks -@all"
  [ "$ord" = 0 ] || fail STREAMS-ACL-ORDER "user $uname grants a command before -@all (the -@all that follows would erase it)"
  case "$uname" in producer) wk='~q:*'; ex="$zexp_producer";; consumer) wk='~q:*'; ex="$zexp_consumer";; deadletter) wk='~dlq:*'; ex="$zexp_deadletter";; janitor) wk='~q:*'; ex="$zexp_janitor";; monitor) wk='%r~q:* %r~dlq:*'; ex="$zexp_monitor";; *) wk='?'; ex='';; esac
  [ "${keys# }" = "$wk" ] || fail STREAMS-ACL-KEYS "user $uname key patterns must be exactly '$wk', got '${keys# }'"
  gotc=" "; for c in $cmds; do case "$zbase" in *" $c "*) ;; *) gotc="$gotc$c ";; esac; done
  for c in $gotc; do
    case " $ex " in *" $c "*) continue;; esac
    case "$c" in xdel|xtrim|del|unlink|xgroup*|flush*|keys|scan|eval*|config*|shutdown|debug|xsetid|xclaim) fail STREAMS-ACL-DESTROY "user $uname is granted +$c: it can destroy or enumerate queue state";; *) fail STREAMS-ACL-CMD "user $uname is granted +$c, outside its contract";; esac
  done
  for c in $ex; do case "$gotc" in *" $c "*) ;; *) fail STREAMS-ACL-CMD "user $uname lacks +$c: the shipped client could not do its job";; esac; done
  for b in $zbase; do case " $cmds " in *" $b "*) ;; *) fail STREAMS-ACL-CMD "user $uname lacks the connection baseline +$b";; esac; done
done < <(printf '%s\n' "$za")
printf '%s\n' "$za" | grep -vE '^user default ' | grep -qE ' #__[a-z]+_sha256__( |$)' || fail STREAMS-ACL-NOPASS 'users carry no #__X_SHA256__ placeholder: gen-streams-acl.sh would render nothing'
for u in producer consumer deadletter janitor monitor admin; do grep -qE "for u in .*\\b$u\\b" "$Z/bootstrap/gen-streams-acl.sh" || fail STREAMS-GENACL "gen-streams-acl.sh does not render the $u password hash"; done
fi   # zb
if zb EXPORTER; then
# exporter
ZE="$Z/compose.streams-observability.yml"; zeact="$(active "$ZE")"
grep -q 'rediss://' "$ZE" || fail STREAMS-EXPORTER 'streams exporter must connect with rediss://'
grep -q -- '--tls-ca-cert-file' "$ZE" || fail STREAMS-EXPORTER 'streams exporter must verify the server certificate (--tls-ca-cert-file)'
grep -q -- '--check-single-streams=' "$ZE" || fail STREAMS-EXPORTER 'streams exporter must list its streams with --check-single-streams (no key scan)'
grep -qE -- '--check-streams|--check-keys|--check-single-keys' "$ZE" && fail STREAMS-EXPORTER 'streams exporter must not SCAN application keys (--check-streams/--check-keys)'
while IFS= read -r line; do
  case "$line" in ''|'#'*) continue;; esac
  re="$(printf '%s' "$line" | sed -E 's/^deny +//; s/ +#.*$//')"
  printf '%s\n' "$zeact" | grep -qE -- "$re" && fail STREAMS-EXPORTER "compose.streams-observability.yml matches the denied pattern /$re/"
done < "$U/observability/exporter-allowlist.txt"
fi   # zb
if zb OBS; then
# observability parity
ZR="$U/observability/alerts/streams.rules.yml"
zused="$(grep -vE '^[[:space:]]*#' "$ZR" | grep -oE 'redis_[a-z_]+' | sort -u)"
zreq="$(sed 's/[[:space:]]*#.*$//' "$Z/observability/required-metrics.txt" | grep -oE '^redis_[a-z_]+' | sort -u)"
for m in $zused; do printf '%s\n' "$zreq" | grep -qx "$m" || fail STREAMS-OBS "alert rules use $m which is not in streams required-metrics.txt"; done
while IFS= read -r line; do
  case "$line" in redis_*) ;; *) continue;; esac
  m="${line%%[[:space:]]*}"
  printf '%s\n' "$zused" | grep -qx "$m" || printf '%s' "$line" | grep -q 'dashboard-only' || fail STREAMS-OBS "$m is required but no streams alert uses it and the comment lacks dashboard-only"
done < "$Z/observability/required-metrics.txt"
for a in $(grep -E '^[[:space:]]+- alert:' "$ZR" | sed 's/.*alert: *//'); do
  grep -qE "^#+ +$a( |\$)" "$Z/observability/RUNBOOK.md" || fail STREAMS-OBS "alert $a has no '## $a' section in streams RUNBOOK.md"
  grep -qE "alertname: $a\$" "$U/observability/alerts/streams.rules.test.yml" || fail STREAMS-OBS "alert $a has no case in streams.rules.test.yml"
  grep -q "runbook_anchor: \"$(printf '%s' "$a" | tr A-Z a-z)\"" "$ZR" || fail STREAMS-OBS "alert $a lacks runbook_anchor"
done
for a in StreamsSweepStale StreamsSweepJanitorDown StreamsDown StreamsExporterAbsent StreamsAofUnhealthy StreamsMemoryNearMax StreamsBacklogLag StreamsPendingStuck StreamsGroupNoConsumers StreamsNoGroup StreamsStreamAbsent StreamsEntriesLost StreamsConsumerStalled StreamsDeadLetters StreamsLagUnknown; do
  grep -qE "alert: $a\$" "$ZR" || fail STREAMS-OBS "required alert $a is missing"
done
fi   # zb
if zb EXPECTED; then
ZE="$Z/compose.streams-observability.yml"; [ -n "${zeact+x}" ] || zeact="$(active "$ZE")"   # the exporter group may have been skipped
# the expected streams: ONE list (observability/expected-streams.txt) the absent-stream alert is rendered from and the exporter lists
zex="$(bash "$Z/bootstrap/render-expected-streams.sh" --print 2>&1)" || fail STREAMS-EXPECTED "expected-streams.txt does not render: $zex"
zgot="$(grep -A1 -F 'expected-streams: rendered' "$ZR" | sed -n 2p | sed -E 's/^[[:space:]]*expr:[[:space:]]*//')"
[ "$(grep -c -F 'expected-streams: rendered' "$ZR")" = 1 ] && [ "$zgot" = "$zex" ] || fail STREAMS-EXPECTED 'StreamsStreamAbsent drifted from observability/expected-streams.txt: run bootstrap/render-expected-streams.sh --write'
zblk="$(awk '/alert: StreamsStreamAbsent$/ {f=1; next} /^      - alert:/ {f=0} f' "$ZR" | grep -v -e '^[[:space:]]*#' -e '^[[:space:]]*expr:' | grep -E 'q:[A-Za-z0-9_]' || true)"
[ -z "$zblk" ] || fail STREAMS-EXPECTED 'StreamsStreamAbsent names a stream outside its rendered expr line'
while IFS= read -r zs; do
  zs="${zs%%#*}"; zs="${zs//[[:space:]]/}"; [ -n "$zs" ] || continue
  printf '%s\n' "$zeact" | grep -qE -- "--check-single-streams=([^ ,]+,)*$zs(,|[[:space:]]|\$)" || fail STREAMS-EXPECTED "expected stream $zs is not in the exporter's --check-single-streams list: the absent-stream alert would fire forever"
done < "$Z/observability/expected-streams.txt"
fi   # zb
if zb CLIENT FUNC LIBVER SWEEP-FLOOR; then
# the sweep function: ONE name, guarded by pending and idle, registered under the name the janitor's ACL grants
ZF="$Z/conf/functions/streamguards.lua"
[ "$(grep -c "register_function" "$ZF")" = 2 ] && grep -q "register_function('sweep_consumer'" "$ZF" && grep -q "register_function('streamguards_version'" "$ZF" || fail STREAMS-FUNC 'streamguards.lua must register exactly two functions, sweep_consumer and streamguards_version'
grep -q 'if r.pending > 0 then return' "$ZF" && grep -q 'if r.idle < min_idle then return' "$ZF" || fail STREAMS-FUNC 'sweep_consumer must keep the pending and idle guards before DELCONSUMER'
awk '/DELCONSUMER/ {d=NR} /r.pending > 0/ {p=NR} /r.idle < min_idle/ {i=NR} END {exit !(p && i && d && p < d && i < d)}' "$ZF" || fail STREAMS-FUNC 'the guards of sweep_consumer must come BEFORE the DELCONSUMER call'
grep -qE '^user janitor .* \+fcall\|sweep_consumer( |$)' "$Z/conf/streams.acl.example" || fail STREAMS-FUNC 'the janitor ACL must grant +fcall|sweep_consumer by name'
grep -qE '^user janitor .* \+fcall\|streamguards_version( |$)' "$Z/conf/streams.acl.example" || fail STREAMS-FUNC 'the janitor ACL must grant +fcall|streamguards_version by name (the client checks the library version before a sweep)'
# the library reports a version and the client expects the same one: a changed file with an unchanged client number is a stale library nobody notices
zlv="$(sed -nE 's/^local LIB_VERSION = ([0-9]+)[[:space:]]*$/\1/p' "$ZF")"; zcv="$(sed -nE 's/^LIB_VERSION = ([0-9]+)( .*)?$/\1/p' "$Z/client/streamq.py")"
{ [ -n "$zlv" ] && [ "$zlv" = "$zcv" ]; } || fail STREAMS-FUNC "streamguards.lua LIB_VERSION ($zlv) and streamq.py LIB_VERSION ($zcv) must be the same number"
# reference client: the trim policy and the producer contract are properties of the code
ZC="$Z/client/streamq.py"; zcode="$(grep -vE '^[[:space:]]*#' "$ZC")"
printf '%s\n' "$zcode" | grep -qE '"XTRIM", stream, "MINID"' || fail STREAMS-CLIENT 'the janitor must trim with XTRIM ... MINID <safe bound>'
printf '%s\n' "$zcode" | grep -qE '"(MAXLEN|XDEL)"' && fail STREAMS-CLIENT 'streamq.py uses MAXLEN or XDEL: a blind trim drops unacknowledged entries, a queue never deletes'
printf '%s\n' "$zcode" | grep -qi 'NOACK' && fail STREAMS-CLIENT 'streamq.py sends NOACK: XREADGROUP NOACK silently drops at-least-once'
printf '%s\n' "$zcode" | grep -qE 'pending_info\(eid\)' && printf '%s\n' "$zcode" | grep -qE 'owner != self\.name' || fail STREAMS-CLIENT 'the consumer must re-check ownership (XPENDING owner == self) before running and before XACK'
printf '%s\n' "$zcode" | grep -qE '"NOMKSTREAM"' || fail STREAMS-CLIENT 'the producer must XADD with NOMKSTREAM'
# the sweep idle bound has a floor in code: 60 s and 10 x the claim min-idle, refused below it
printf '%s\n' "$zcode" | grep -qE '^SWEEP_FLOOR_MS = (6[0-9]{4}|[7-9][0-9]{4}|[0-9]{6,})( |$)' || fail STREAMS-SWEEP-FLOOR 'streamq.py SWEEP_FLOOR_MS must be at least 60000'
printf '%s\n' "$zcode" | grep -qE 'floor = max\(SWEEP_FLOOR_MS, 10 \* self\.claim_min_idle_ms\)' && printf '%s\n' "$zcode" | grep -qE 'if idle_ms < floor and not self\._floor_override' && printf '%s\n' "$zcode" | grep -qE 'raise ValueError' || fail STREAMS-SWEEP-FLOOR 'sweep_consumers must refuse an idle bound below max(SWEEP_FLOOR_MS, 10 x claim min-idle)'
printf '%s\n' "$zcode" | grep -qE '^    def sweep_consumers\(self, stream, group, idle_ms=DEFAULT_SWEEP_IDLE_MS(, _before_call=None)?\):' || fail STREAMS-SWEEP-FLOOR 'sweep_consumers must default its bound to DEFAULT_SWEEP_IDLE_MS and take no floor override as a parameter'
# the sweep never runs against an absent or foreign-version library: the version is checked before the list is read, and a reload retries once
printf '%s\n' "$zcode" | grep -qE '^    def library_version\(self\):' && printf '%s\n' "$zcode" | grep -qE '"FCALL", "streamguards_version", 0' || fail STREAMS-LIBVER 'streamq.py must read the library version with FCALL streamguards_version 0'
awk '/^    def _sweep\(/ {f=1} f && /self\.ensure_library\(\)/ {e=NR} f && /XINFO", "CONSUMERS"/ {x=NR} END {exit !(e && x && e < x)}' "$ZC" || fail STREAMS-LIBVER 'Janitor._sweep must call ensure_library() BEFORE it reads the consumer list (a missing library must not read as "nothing to do")'
printf '%s\n' "$zcode" | grep -qE 'if have is not None and have > LIB_VERSION:' || fail STREAMS-LIBVER 'streamq.py must refuse to replace a library NEWER than the client (two client versions would undo each other for ever)'
printf '%s\n' "$zcode" | grep -qE 'if have == LIB_VERSION:' && printf '%s\n' "$zcode" | grep -qE 'raise LibraryError' && printf '%s\n' "$zcode" | grep -qE 'FUNCTION", "LOAD", "REPLACE"' || fail STREAMS-LIBVER 'streamq.py must compare the version, raise LibraryError and load with FUNCTION LOAD REPLACE'
fi   # zb
if zb SWEEPMETRIC; then
# the sweep's own metrics: names, producer, alert, runbook, firing AND quiet promtool case
ZJM="$Z/observability/required-metrics-janitor.txt"
zjused="$(grep -vE '^[[:space:]]*#' "$ZR" | grep -oE 'streams_janitor_[a-z_]+' | sort -u)"
zjreq="$(sed 's/[[:space:]]*#.*$//' "$ZJM" | grep -oE '^streams_janitor_[a-z_]+' | sort -u)"
[ -n "$zjused" ] || fail STREAMS-SWEEPMETRIC 'no alert reads a streams_janitor_* series: a failing sweep would page nobody'
for m in $zjused; do printf '%s\n' "$zjreq" | grep -qx "$m" || fail STREAMS-SWEEPMETRIC "alert rules use $m which is not in required-metrics-janitor.txt"; done
while IFS= read -r line; do
  case "$line" in streams_janitor_*) ;; *) continue;; esac
  m="${line%%[[:space:]]*}"
  printf '%s\n' "$zjused" | grep -qx "$m" || printf '%s' "$line" | grep -q 'dashboard-only' || fail STREAMS-SWEEPMETRIC "$m is listed but no alert uses it and the comment lacks dashboard-only"
  grep -qF "$m" "$ZC" || fail STREAMS-SWEEPMETRIC "$m is not produced by streamq.py (an alert on a series nobody exports can never fire)"
done < "$ZJM"
grep -qE '^    def (ok|failed)\(self\):' "$ZC" && awk '/^    def sweep_consumers\(/ {f=1} /^    def _sweep\(/ {f=0} f && /self\.metrics\.failed\(\)/ {a=1} f && /self\.metrics\.ok\(\)/ {b=1} END {exit !(a && b)}' "$ZC" || fail STREAMS-SWEEPMETRIC 'Janitor.sweep_consumers must count a failure and mark a success on its SweepMetrics'
awk '/alert: StreamsSweepStale$/ {f=1; next} /^      - alert:/ {f=0} f' "$ZR" | grep -qE '^[[:space:]]+for: ([1-9][0-9]*m|[1-9][0-9]*h)$' || fail STREAMS-SWEEPMETRIC 'StreamsSweepStale needs a for: clause'
awk '/alert: StreamsSweepStale$/ {f=1; next} /^      - alert:/ {f=0} f' "$ZR" | grep -qE 'severity: (warning|critical)$' || fail STREAMS-SWEEPMETRIC 'StreamsSweepStale needs a severity'
awk '/alert: StreamsSweepStale$/ {f=1; next} /^      - alert:/ {f=0} f' "$ZR" | grep -qE 'absent\(streams_janitor_sweep_last_success_timestamp_seconds' || fail STREAMS-SWEEPMETRIC 'StreamsSweepStale must also fire when the series is absent'
awk '/alert: StreamsSweepJanitorDown$/ {f=1; next} /^      - alert:/ {f=0} f' "$ZR" | grep -qE 'expr: up\{job="streams-janitor"\} == 0$' || fail STREAMS-SWEEPMETRIC 'StreamsSweepJanitorDown must read up{job="streams-janitor"} == 0 (a dead janitor among live ones is invisible to StreamsSweepStale)'
awk '/alert: StreamsSweepJanitorDown$/ {f=1; next} /^      - alert:/ {f=0} f' "$ZR" | grep -qE '^[[:space:]]+for: ([1-9][0-9]*m|[1-9][0-9]*h)$' || fail STREAMS-SWEEPMETRIC 'StreamsSweepJanitorDown needs a for: clause'
awk '/alert: StreamsSweepJanitorDown$/ {f=1; next} /^      - alert:/ {f=0} f' "$ZR" | grep -qE 'severity: (warning|critical)$' || fail STREAMS-SWEEPMETRIC 'StreamsSweepJanitorDown needs a severity'
zrt="$U/observability/alerts/streams.rules.test.yml"
zfire="$(awk '/alertname: StreamsSweepStale$/ {a=1; next} a {if ($0 ~ /exp_alerts: \[\]/) q++; else if ($0 ~ /exp_alerts:/) fi++; a=0} END {print fi+0, q+0}' "$zrt")"
{ [ "${zfire% *}" -ge 1 ] && [ "${zfire#* }" -ge 1 ]; } || fail STREAMS-SWEEPMETRIC "StreamsSweepStale needs a firing AND a quiet promtool case (firing/quiet found: $zfire)"
zfire2="$(awk '/alertname: StreamsSweepJanitorDown$/ {a=1; next} a {if ($0 ~ /exp_alerts: \[\]/) q++; else if ($0 ~ /exp_alerts:/) fi++; a=0} END {print fi+0, q+0}' "$zrt")"
{ [ "${zfire2% *}" -ge 1 ] && [ "${zfire2#* }" -ge 1 ]; } || fail STREAMS-SWEEPMETRIC "StreamsSweepJanitorDown needs a firing AND a quiet promtool case (firing/quiet found: $zfire2)"
fi   # zb
if zb DOC MAKE; then
# docs
ZD="$Z/README.md"; ZCL="$Z/CLIENT.md"
for w in 'at-least-once' 'exactly-once' 'appendfsync' 'kill -9' 'WAIT' 'asynchronous' 'MAXLEN 0' 'deadletter'; do grep -qi -- "$w" "$ZD" || fail STREAMS-DOC "streams README lacks $w"; done
grep -qE '^## Security' "$ZD" || fail STREAMS-DOC 'streams README must carry a `## Security` section naming the producer MAXLEN residual'
grep -q 'streams.rules.test.yml' "$U/Makefile" || fail STREAMS-MAKE 'redis/Makefile verify must run promtool on the streams rules'
grep -qE '^## Not done' "$ZD" || fail STREAMS-DOC 'streams README must carry an honest `## Not done / Not proven` section'
for w in 'same transaction' 'NOACK' 'COUNT x the longest handler time' 'consumer_name' 'ownership' 'cursor'; do grep -qi -- "$w" "$ZCL" || fail STREAMS-DOC "streams CLIENT.md lacks $w"; done
for w in XADD NOMKSTREAM XREADGROUP XACK XAUTOCLAIM XPENDING 'XTRIM' MINID 'DELCONSUMER' 'dead-letter' idem 'at-least-once'; do grep -qi -- "$w" "$ZCL" || fail STREAMS-DOC "streams CLIENT.md lacks $w"; done
fi   # zb
fi
fi
if [ "$fails" = 0 ]; then echo "cache-check: OK"; else echo "cache-check: FAIL $fails"; exit 1; fi
