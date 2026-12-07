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
case "${CACHE_CHECK_ONLY:-}" in ''|manifest|pin|conf|acl|compose|durable|exporter|obs|sec|docs) ;; *) echo "cache-check: unknown CACHE_CHECK_ONLY='$CACHE_CHECK_ONLY' (a typo would run zero rules and pass)"; exit 2;; esac
days() { local y=${1:0:4} m=$((10#${1:5:2})) d=$((10#${1:8:2})); if [ "$m" -le 2 ]; then y=$((y-1)); m=$((m+12)); fi; echo $(( 365*y + y/4 - y/100 + y/400 + (153*(m-3)+2)/5 + d )); }
_lf=""; _lc=""
lockv() { local l; [ "$_lf" = "$1" ] || { _lf="$1"; _lc="$(cat "$1")"; }
  while IFS= read -r l; do case "$l" in "$2 ="*|"$2="*) l="${l#*=}"; l="${l# }"; echo "${l%"${l##*[![:space:]]}"}"; return;; esac; done <<< "$_lc"; }
active() { sed 's/[[:space:]]*#.*$//; s/[[:space:]]*$//' "$1" | grep -v '^$'; }   # directives without comments

for f in redis/image.lock redis/observability/image.lock redis/compose.yml redis/compose.durable.yml \
         redis/compose.observability.yml redis/conf/valkey.conf redis/conf/expected-config.txt redis/conf/users.acl.example \
         redis/observability/required-metrics.txt redis/observability/exporter-allowlist.txt redis/observability/RUNBOOK.md \
         redis/observability/alerts/redis.rules.yml redis/observability/alerts/redis.rules.test.yml redis/README.md redis/Makefile \
         redis/secrets/.gitignore; do need "$ROOT/$f" || exit_missing=1; done
[ -z "$MANIFEST" ] || need "$ROOT/module.json" || exit_missing=1
if [ -f "$ROOT/repo.yaml" ]; then   # an assembled monorepo: its units list (flow or block entries) must carry this unit
  python3 -I - "$ROOT/repo.yaml" <<'PYREPO' || fail REPO-YAML 'repo.yaml has no unit cache/redis path redis'
import re, sys
def repo_units(text):
    """The `units:` list of a repo.yaml, flow ({ k: "v", ... }) or block (- k: v / k: v) entries, keys in any order."""
    units, cur, inu = [], None, False
    for raw in text.splitlines():
        l = re.sub(r"\s+#.*$", "", raw).rstrip()
        if not l.strip() or l.lstrip().startswith("#"): continue
        if re.match(r"^units:\s*$", l): inu = True; continue
        if not inu: continue
        if not l[0].isspace() and not l.startswith("-"): inu = False; continue
        kv = lambda s: {k: v.strip().strip("\"'") for k, v in re.findall(r"([A-Za-z_]+):\s*(\"[^\"]*\"|'[^']*'|[^,}]+)", s)}
        m = re.match(r"^\s*-\s*\{(.*)\}\s*$", l)
        if m: units.append(kv(m.group(1))); cur = None; continue
        m = re.match(r"^\s*-\s*([A-Za-z_]+:.*)$", l)
        if m: cur = kv(m.group(1)); units.append(cur); continue
        m = re.match(r"^\s+([A-Za-z_]+:.*)$", l)
        if m and cur is not None: cur.update(kv(m.group(1)))
    return units
want = {"id": "redis", "kind": "cache", "language": "redis", "path": "redis"}
sys.exit(0 if any(all(x.get(k) == v for k, v in want.items()) for x in repo_units(open(sys.argv[1]).read())) else 1)
PYREPO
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
[ "$(refs "$U/compose.yml")" = "$(want_ref "$U/image.lock" valkey)" ] || fail PIN-COMPOSE "compose.yml image is not $(want_ref "$U/image.lock" valkey)"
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
if want acl; then
A0="$U/conf/users.acl.example"
# Valkey parses ACL tokens case-insensitively: check a lowercased copy (key-pattern case does not matter to the rules)
A="$(mktemp)"; tr 'A-Z' 'a-z' < "$A0" > "$A"
grep -qE '^user default off( |$)' "$A" || fail ACL-DEFAULT 'users.acl.example must contain `user default off`'
dl="$(grep '^user default ' "$A" | head -1)"
for t in ${dl#user default }; do case "$t" in off|resetkeys|resetchannels|-@all) ;; *) fail ACL-DEFAULT "default user carries '$t': it must be off with no grants";; esac; done
grep -E '^user ' "$A" | grep -qE '(^| )(nopass|>)' && fail ACL-NOPASS 'ACL users must carry a #sha256 hash: no nopass, no >plaintext'
# effective rule order per user: an ALLOWLIST of key patterns, no category grant after -@dangerous,
# no scripting, and no key-enumeration command for a service user
while read -r _ uname urest; do
  case "$uname" in default|admin) continue;; esac
  dd=0; keys=""; tr=0; cc=0
  for t in $urest; do
    case "$t" in
      -@dangerous) dd=1;;
      +@all|allcommands|+@dangerous|+@admin|+@scripting|+eval|+evalsha|+script*|+flush*|+debug|+shutdown|+keys|+config\|set|+replicaof|+module*) fail ACL-DANGEROUS "user $uname is granted $t";;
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
  [ "$tr" = 0 ] || fail ACL-TRACKING "user $uname can CLIENT TRACKING (invalidations name other services' keys): add -client|tracking after the grants"
  [ "$cc" = 0 ] || fail ACL-TRACKING "user $uname can CLIENT CACHING: add -client|caching after the grants"
  [ "$dd" = 1 ] || fail ACL-DANGEROUS "user $uname lacks -@dangerous"
  if [ "$uname" = monitor ]; then [ "${keys# }" = '%r~*' ] || fail ACL-NAMESPACE "monitor key patterns must be exactly %R~*, got '${keys# }'"
  else [ "${keys# }" = "~$uname:*" ] || fail ACL-NAMESPACE "user $uname key patterns must be exactly ~$uname:*, got '${keys# }'"; fi
done < <(grep '^user ' "$A")
grep -E '^user ' "$A" | grep -vE '^user default ' | grep -qvE ' on ' && fail ACL-ON 'a named user is not `on`'
grep -q '^user monitor ' "$A" && grep '^user monitor ' "$A" | grep -qE ' \+@all( |$)| ~\*( |$)' && fail ACL-MONITOR 'monitor must be read-only (%R~*) and not +@all'
rm -f "$A"

fi
# --- compose hardening
if want compose; then
for f in compose.yml compose.observability.yml; do
  F="$U/$f"
  grep -qE '^[[:space:]]+read_only: true' "$F" || fail COMPOSE-HARDEN "$f: read_only: true missing"
  grep -qE 'cap_drop: \[ALL\]' "$F" || fail COMPOSE-HARDEN "$f: cap_drop [ALL] missing"
  grep -q 'no-new-privileges:true' "$F" || fail COMPOSE-HARDEN "$f: no-new-privileges missing"
  grep -qE '^[[:space:]]+healthcheck:' "$F" || fail COMPOSE-HARDEN "$f: healthcheck missing"
  grep -qE '^[[:space:]]+mem_limit:' "$F" || fail COMPOSE-HARDEN "$f: mem_limit missing"
  grep -qE '^[[:space:]]+user: "([0-9]+|\$\{[A-Z_]+:-[0-9]+\}):([0-9]+|\$\{[A-Z_]+:-[0-9]+\})"' "$F" && ! grep -qE '^[[:space:]]+user: "0:' "$F" || fail COMPOSE-HARDEN "$f: must run as a non-root numeric user"
done
for f in compose.yml compose.durable.yml compose.observability.yml; do
  grep -qE '^[[:space:]]*ports:' "$U/$f" && fail COMPOSE-PORTS "$f publishes ports: the cache is reachable only on the compose network"
  grep -qE '^[[:space:]]*(environment|env_file):' "$U/$f" && fail COMPOSE-ENV "$f has environment/env_file: secrets are files, never environment"
  grep -qE 'privileged: *true|network_mode: *host|pid: *host' "$U/$f" && fail COMPOSE-HARDEN "$f: privileged/host namespace"
done
grep -qE '^[[:space:]]+secrets:' "$U/compose.yml" || fail COMPOSE-SECRETS 'compose.yml mounts no secrets'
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
# --- docs and make
if want docs; then
RD="$U/README.md"
grep -q 'Valkey' "$RD" && grep -q 'BSD' "$RD" && grep -qi 'cache-redis' "$RD" || fail DOC-ENGINE 'README must say the engine is Valkey, why (BSD), and that the module id is cache-redis'
for w in XFetch jitter single-flight cache-aside; do grep -qi -- "$w" "$RD" || fail DOC-PATTERN "README lacks the $w section"; done
grep -qE '^unexport CACHE_CHECK_ONLY' "$U/Makefile" || fail MAKE 'redis/Makefile must unexport CACHE_CHECK_ONLY'
for t in check-fast verify test; do grep -qE "^$t:" "$U/Makefile" || fail MAKE "redis/Makefile lacks target $t"; done

fi
if [ "$fails" = 0 ]; then echo "cache-check: OK"; else echo "cache-check: FAIL $fails"; exit 1; fi
