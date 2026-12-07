#!/usr/bin/env bash
# cache-selftest.sh - HERMETIC selftest of scripts/cache-check.sh against the REAL module
# files: a control run must be green, then ONE MUTATION PER RULE, each copied to a scratch
# tree the same way as the control, each required to turn the check RED with the rule's tag.
# A patch that does not change its file is a failure (the mutant would be vacuous).
# No docker, no network. Usage: bash scripts/tests/cache-selftest.sh
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
CHECK="$ROOT/scripts/cache-check.sh"
if [ -f "$ROOT/module.json" ]; then MANI=--manifest; echo "manifest cases: run"; else MANI=""; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0   # the repo-side guard reads only the announcement above
S="$(mktemp -d "${TMPDIR:-/tmp}/cache-selftest.XXXXXX")"
trap 'rm -r "$S"' EXIT
export CACHE_CHECK_NOW=2026-12-04
n=0; red=0; bad=0

# ONE shared tree; a mutation edits files in it, the files it touched are restored from the real
# module after each run (no per-mutant copy of the tree).
D="$S/w"; mkdir -p "$D"; cp -R "$ROOT/redis" "$ROOT/scripts" "$D/"; [ -z "$MANI" ] || cp "$ROOT/module.json" "$D/"
TOUCHED=""
touch_() { TOUCHED="$TOUCHED $1"; }
sub()   { local f="$D/$1"; touch_ "$1"; sed -E "$2" "$f" > "$f.new" && mv "$f.new" "$f"; }       # sub <file> <sed expr>
after() { local f="$D/$1"; touch_ "$1"; awk -v pat="$2" -v txt="$3" '{print} $0 ~ pat && !done {print txt; done=1}' "$f" > "$f.new" && mv "$f.new" "$f"; }
addf()  { touch_ "$1"; mkdir -p "$(dirname "$D/$1")"; printf '%s\n' "$2" > "$D/$1"; }
restore() { local f; for f in $TOUCHED; do if [ -f "$ROOT/$f" ]; then cp "$ROOT/$f" "$D/$f"; else rm -f "$D/$f"; fi; done; TOUCHED=""; }

# control: same copy procedure, no change
# SELFTEST_COUNT_ONLY=1: print `would run: N ok` (the number of cases the full run counts as ok, counted by the SAME mut/bmut calls that drive it, with the
# same --manifest gate) and exit before any case executes; the repo-side guard compares it with the assembled run. Unset, nothing here changes.
CNT=${SELFTEST_COUNT_ONLY:-}
if [ -z "$CNT" ]; then
out="$(bash "$CHECK" ${MANI:+"$MANI"} "$D" 2>&1)"; rc=$?
if [ $rc -ne 0 ] || ! printf '%s' "$out" | grep -q '^cache-check: OK'; then echo "CONTROL RED (fix the module first):"; printf '%s\n' "$out" | head -n 15; exit 1; fi
echo "control: GREEN ($(printf '%s' "$out" | tail -n 1))"
fi

mut() { # mut <name> <TAG> <mutation function name> [env assignment]
  n=$((n+1)); [ -z "$CNT" ] || return 0; TOUCHED=""
  "$3"
  local changed=0 f
  for f in $TOUCHED; do { [ -f "$ROOT/$f" ] && cmp -s "$ROOT/$f" "$D/$f"; } || changed=1; done
  if [ "$changed" = 0 ] && [ -z "${4:-}" ]; then
    bad=$((bad+1)); echo "VACUOUS  $1 (the patch changed nothing)"; restore; return
  fi
  local o rc
  local sec
  case "$2" in PIN*) sec=pin;; CONF*) sec=conf;; ACL*) sec=acl;; COMPOSE*) sec=compose;; DURABLE*) sec=durable;; EXPORTER*) sec=exporter;; OBS*) sec=obs;; SEC*) sec=sec;; DOC*|MAKE*) sec=docs;; MANIFEST*) sec=manifest;; *) sec="";; esac
  o="$(env ${4:-X=1} CACHE_CHECK_ONLY="$sec" bash "$CHECK" ${MANI:+"$MANI"} "$D" 2>&1)"; rc=$?
  restore
  if [ $rc -ne 0 ] && printf '%s' "$o" | grep -q "^FAIL $2:"; then red=$((red+1)); echo "RED      $1 -> $(printf '%s' "$o" | grep -m1 "^FAIL $2:" | cut -c1-110)"
  else bad=$((bad+1)); echo "NOT-RED  $1 (wanted FAIL $2, rc=$rc, got: $(printf '%s' "$o" | tail -n 2 | tr '\n' '|' | cut -c1-160))"; fi
}

m_latest()   { sub redis/image.lock 's/^valkey.tag = .*/valkey.tag = latest/'; }
m_digest()   { sub redis/image.lock 's/^valkey.digest = .*/valkey.digest = sha256:abc/'; }
m_index()    { sub redis/image.lock 's/^valkey.digest = .*/valkey.digest = sha256:ca8d8948b0cba1138480c813db24b6bdcad15d6e72a506c09905028d200a1ad0/'; }
m_platform() { sub redis/image.lock '/^valkey.digest.linux\/amd64/d'; }
m_age()      { sub redis/image.lock 's/^valkey.released_utc = .*/valkey.released_utc = 2026-12-01/'; }
m_composeimg() { sub redis/compose.yml 's|9\.2\.1-alpine@|9.2.0-alpine@|'; }
m_exportimg()  { sub redis/compose.observability.yml 's|v1\.99\.0-alpine@|v1.98.0-alpine@|'; }
m_plainport()  { sub redis/conf/valkey.conf 's/^port 0$/port 6379/'; }
m_maxmem()     { sub redis/conf/valkey.conf 's/^maxmemory 268435456$/maxmemory 0/'; }
m_policy()     { sub redis/conf/valkey.conf 's/^maxmemory-policy .*/maxmemory-policy noeviction/'; }
m_protected()  { sub redis/conf/valkey.conf 's/^protected-mode yes/protected-mode no/'; }
m_aof()        { sub redis/conf/valkey.conf 's/^appendonly no/appendonly yes/'; }
m_requirepass(){ after redis/conf/valkey.conf '^aclfile' 'requirepass hunter2'; }
m_debug()      { sub redis/conf/valkey.conf 's/^enable-debug-command no/enable-debug-command yes/'; }
m_expected()   { sub redis/conf/expected-config.txt 's/^maxmemory 268435456/maxmemory 134217728/'; }
m_tlsold()     { sub redis/conf/valkey.conf 's/^tls-protocols .*/tls-protocols "TLSv1.1 TLSv1.2"/'; }
m_defaulton()  { sub redis/conf/users.acl.example 's/^user default off/user default on nopass/'; }
m_dangerous()  { sub redis/conf/users.acl.example '/^user app /s/ -@dangerous//'; }
m_namespace()  { sub redis/conf/users.acl.example '/^user app /s/ ~app:\*/ ~*/'; }
m_plainpw()    { sub redis/conf/users.acl.example '/^user app /s/#__APP_SHA256__/>hunter2/'; }
m_plusall()    { sub redis/conf/users.acl.example '/^user app /s/$/ +@all/'; }
m_rw()         { sub redis/conf/users.acl.example '/^user app /s/$/ %RW~*/'; }
m_scan()       { sub redis/conf/users.acl.example '/^user app /s/$/ +scan/'; }
m_keyspace()   { sub redis/conf/users.acl.example '/^user app /s/ \+@string/ +@keyspace +@string/'; }
m_evalsha()    { sub redis/conf/users.acl.example '/^user app /s/$/ +evalsha/'; }
m_chan()       { sub redis/conf/users.acl.example '/^user app /s/$/ \&*/'; }
m_tracking()   { sub redis/conf/users.acl.example 's/ -client\|tracking//'; }
m_tracking2()  { sub redis/conf/users.acl.example '/^user app /s/$/ +client|tracking/'; }
m_defgrant()   { sub redis/conf/users.acl.example 's/^user default off$/user default off +@all ~*/'; }
m_tlsca()      { sub redis/bootstrap/tls-init.sh 's/keyCertSign/keyEncipherment/g'; }
m_unexport()   { sub redis/Makefile 's/^unexport/#unexport/'; }
m_upper1()     { sub redis/conf/users.acl.example '/^user app /s/$/ +CLIENT|TRACKING/'; }
m_upper2()     { sub redis/conf/users.acl.example '/^user app /s/$/ +FLUSHALL/'; }
m_upper3()     { sub redis/conf/users.acl.example '/^user app /s/$/ +Scan/'; }
m_upper4()     { sub redis/conf/users.acl.example '/^user app /s/$/ +CLIENT/'; }
m_pubsub()     { sub redis/conf/users.acl.example '/^user app /s/$/ +subscribe/'; }
m_monitorall() { sub redis/conf/users.acl.example '/^user monitor /s/ \+ping/ +@all +ping/'; }
m_ports()      { after redis/compose.yml '^    restart:' '    ports: ["0.0.0.0:6379:6379"]'; }
m_capdrop()    { sub redis/compose.yml 's/cap_drop: \[ALL\]/cap_add: [NET_ADMIN]/'; }
m_readonly()   { sub redis/compose.yml 's/read_only: true/read_only: false/'; }
m_health()     { sub redis/compose.yml 's/^    healthcheck:/    xhealthcheck:/'; }
m_root()       { sub redis/compose.yml 's/user: "\$\{CACHE_UID:-999\}:/user: "0:/'; }
m_envpw()      { after redis/compose.yml '^    restart:' '    environment: [REDIS_PASSWORD=hunter2]'; }
m_durable()    { sub redis/compose.durable.yml 's/- noeviction/- allkeys-lfu/'; }
m_skiptls()    { sub redis/compose.observability.yml 's|--tls-ca-cert-file=/run/secrets/tls_ca|--skip-tls-verification|'; }
m_plainexp()   { sub redis/compose.observability.yml 's|rediss://|redis://|'; }
m_allowdel()   { sub redis/observability/exporter-allowlist.txt '/^deny --skip-tls-verification/d'; }
m_metric()     { sub redis/observability/alerts/redis.rules.yml 's/expr: redis_up == 0/expr: redis_up == 0 or redis_unlisted_total > 1/'; }
m_orphan()     { addf redis/observability/required-metrics.txt "$(cat "$ROOT/redis/observability/required-metrics.txt")
redis_orphan_total                        # no alert and no dashboard note"; }
m_runbook()    { sub redis/observability/RUNBOOK.md 's/^## CacheDown/## Something else/'; }
m_alerttest()  { sub redis/observability/alerts/redis.rules.test.yml 's/alertname: CacheDown/alertname: CacheDownX/'; }
m_alertgone()  { sub redis/observability/alerts/redis.rules.yml 's/- alert: CacheEvictions/- alert: CacheEvictionsRenamed/'; }
m_secretfile() { addf redis/secrets/app_password "0123456789abcdef0123456789abcdef0123456789abcdef"; }
m_privkey()    { addf redis/conf/leaked.pem "$(printf -- '-----BEGIN %s-----' 'PRIVATE KEY')"; }
m_gitignore()  { sub redis/secrets/.gitignore 's/^\*$/# nothing/'; }
m_readme()     { sub redis/README.md 's/Valkey/Engine/g'; }
m_xfetch()     { sub redis/README.md 's/XFetch/Xf/g'; }
m_make()       { sub redis/Makefile 's/^verify:/verifyx:/'; }
m_manifest()   { sub module.json 's/"unit_kind": "cache"/"unit_kind": "database"/'; }
m_unitkind()   { sub module.json 's/"path": "redis"/"path": "cache"/'; }

mut "image tag latest"                 PIN-LATEST      m_latest
mut "digest not sha256:64hex"          PIN-DIGEST      m_digest
mut "index digest = platform digest"   PIN-INDEX       m_index
mut "platform digest missing"          PIN-PLATFORM    m_platform
mut "release younger than 7 days"      PIN-AGE         m_age
mut "lock older than 365 days"         PIN-STALE       true "CACHE_CHECK_NOW=2028-01-01"
mut "compose image != lock"            PIN-COMPOSE     m_composeimg
mut "exporter image != lock"           PIN-EXPORTER    m_exportimg
mut "plaintext port 6379"              CONF-TLS        m_plainport
mut "old TLS protocol allowed"         CONF-TLS        m_tlsold
mut "maxmemory 0"                      CONF-MAXMEMORY  m_maxmem
mut "policy noeviction on the cache"   CONF-POLICY      m_policy
mut "protected-mode no"                CONF-PROTECTED  m_protected
mut "appendonly yes on the cache"      CONF-PERSIST    m_aof
mut "requirepass in conf"              CONF-AUTH       m_requirepass
mut "enable-debug-command yes"         CONF-DANGER     m_debug
mut "expected-config drifts from conf" CONF-EXPECTED   m_expected
mut "default user on nopass"           ACL-DEFAULT     m_defaulton
mut "app loses -@dangerous"            ACL-DANGEROUS   m_dangerous
mut "app key pattern ~*"               ACL-NAMESPACE   m_namespace
mut "plaintext >password in ACL"       ACL-NOPASS      m_plainpw
mut "+@all after -@dangerous (override)" ACL-DANGEROUS m_plusall
mut "app gets %RW~* on every key"     ACL-NAMESPACE   m_rw
mut "app gets channel access"         ACL-NAMESPACE   m_chan
mut "app granted +scan"               ACL-KEYSPACE    m_scan
mut "app granted +@keyspace"          ACL-KEYSPACE    m_keyspace
mut "app granted +evalsha"            ACL-DANGEROUS   m_evalsha
mut "app loses -client|tracking"      ACL-TRACKING    m_tracking
mut "app re-granted +client|tracking" ACL-TRACKING    m_tracking2
mut "default user carries grants"     ACL-DEFAULT     m_defgrant
mut "test CA loses keyCertSign"       SEC-TLS         m_tlsca
mut "Makefile stops unexporting"      MAKE            m_unexport
mut "app +CLIENT|TRACKING (upper case)" ACL-TRACKING   m_upper1
mut "app +FLUSHALL (upper case)"      ACL-DANGEROUS   m_upper2
mut "app +Scan (mixed case)"          ACL-KEYSPACE    m_upper3
mut "app +CLIENT (whole container)"   ACL-TRACKING    m_upper4
mut "app +subscribe"                  ACL-PUBSUB      m_pubsub
mut "monitor gets +@all"               ACL-MONITOR     m_monitorall
mut "published port"                   COMPOSE-PORTS   m_ports
mut "cap_drop removed"                 COMPOSE-HARDEN  m_capdrop
mut "read_only false"                  COMPOSE-HARDEN  m_readonly
mut "healthcheck removed"              COMPOSE-HARDEN  m_health
mut "runs as root"                     COMPOSE-HARDEN  m_root
mut "password in environment"          COMPOSE-ENV     m_envpw
mut "durable overlay evicts"           DURABLE         m_durable
mut "exporter --skip-tls-verification" EXPORTER-DENY   m_skiptls
mut "exporter plaintext redis://"      EXPORTER-TLS    m_plainexp
mut "allowlist drops the skip-tls ban" EXPORTER-DENY   m_allowdel
mut "alert uses unlisted metric"       OBS-METRIC      m_metric
mut "required metric nobody uses"      OBS-ORPHAN      m_orphan
mut "runbook section missing"          OBS-RUNBOOK     m_runbook
mut "alert without a promtool case"    OBS-ALERT-TEST  m_alerttest
mut "required alert renamed away"      OBS-ALERT       m_alertgone
mut "real secret file in secrets/"     SEC-TREE        m_secretfile
mut "private key block in tree"        SEC-KEY         m_privkey
mut "secrets/.gitignore weakened"      SEC-GITIGNORE   m_gitignore
mut "README loses the engine note"     DOC-ENGINE      m_readme
mut "README loses XFetch"              DOC-PATTERN     m_xfetch
mut "Makefile loses verify"            MAKE            m_make
[ -z "$MANI" ] || mut "module.json unit_kind wrong"      MANIFEST        m_manifest
[ -z "$MANI" ] || mut "module.json unit path wrong"      MANIFEST        m_unitkind

[ -z "$CNT" ] || { echo "would run: $((n + 1)) ok"; exit 0; }   # every mut call + the bogus-selector case
n=$((n+1)); o="$(CACHE_CHECK_ONLY=bogus bash "$CHECK" ${MANI:+"$MANI"} "$D" 2>&1)"; rc=$?
if [ $rc -eq 2 ]; then red=$((red+1)); echo "RED      unknown CACHE_CHECK_ONLY=bogus -> rc 2"; else bad=$((bad+1)); echo "NOT-RED  unknown CACHE_CHECK_ONLY (rc=$rc)"; fi
echo "cache-selftest: $red ok (mutations RED of $n), not-red/vacuous $bad"
[ "$bad" = 0 ] && [ "$red" = "$n" ]
