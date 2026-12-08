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
  case "$2" in STREAMS*) sec=streams;; PIN*) sec=pin;; CONF*) sec=conf;; ACL*) sec=acl;; COMPOSE*) sec=compose;; DURABLE*) sec=durable;; EXPORTER*) sec=exporter;; OBS*) sec=obs;; SEC*) sec=sec;; DOC*|MAKE*) sec=docs;; MANIFEST*) sec=manifest;; *) sec="";; esac
  o="$(env ${4:-X=1} CACHE_CHECK_ONLY="$sec" bash "$CHECK" ${MANI:+"$MANI"} "$D" 2>&1)"; rc=$?
  restore
  if [ $rc -ne 0 ] && printf '%s' "$o" | grep -q "^FAIL $2:"; then red=$((red+1)); echo "RED      $1 -> $(printf '%s' "$o" | grep -m1 "^FAIL $2:" | cut -c1-110)"
  else bad=$((bad+1)); echo "NOT-RED  $1 (wanted FAIL $2, rc=$rc, got: $(printf '%s' "$o" | tail -n 2 | tr '\n' '|' | cut -c1-160))"; fi
}

gmut() { # gmut <name> <mutation function>: an HONEST variant that must stay GREEN (the rule must not over-refuse)
  n=$((n+1)); [ -z "$CNT" ] || return 0; TOUCHED=""
  "$2"
  local changed=0 f o rc
  for f in $TOUCHED; do { [ -f "$ROOT/$f" ] && cmp -s "$ROOT/$f" "$D/$f"; } || changed=1; done
  if [ "$changed" = 0 ]; then bad=$((bad+1)); echo "VACUOUS  $1 (the patch changed nothing)"; restore; return; fi
  o="$(CACHE_CHECK_ONLY=streams bash "$CHECK" ${MANI:+"$MANI"} "$D" 2>&1)"; rc=$?
  restore
  if [ $rc -eq 0 ] && printf '%s' "$o" | grep -q '^cache-check: OK'; then red=$((red+1)); echo "GREEN    $1 stays green"
  else bad=$((bad+1)); echo "OVER-REFUSED  $1 (rc=$rc: $(printf '%s' "$o" | grep -m1 '^FAIL' | cut -c1-140))"; fi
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

# --- streams overlay (redis/streams): one mutation per rule, then honest variants that must stay green
S_ACL=redis/streams/conf/streams.acl.example
S_CONF=redis/streams/conf/valkey-streams.conf
S_DC=redis/streams/compose.streams.yml
S_OB=redis/streams/compose.streams-observability.yml
s_pin()        { sub $S_DC 's|9\.2\.1-alpine@|9.2.0-alpine@|'; }
s_pinexp()     { sub $S_OB 's|v1\.99\.0-alpine@|v1.98.0-alpine@|'; }
s_aof()        { sub $S_CONF 's/^appendonly yes/appendonly no/'; }
s_fsyncno()    { sub $S_CONF 's/^appendfsync everysec/appendfsync no/'; }
s_rewrite()    { sub $S_CONF 's/^no-appendfsync-on-rewrite no/no-appendfsync-on-rewrite yes/'; }
s_policy()     { sub $S_CONF 's/^maxmemory-policy .*/maxmemory-policy allkeys-lru/'; }
s_port()       { sub $S_CONF 's/^port 0$/port 6379/'; }
s_reqpass()    { after $S_CONF '^aclfile' 'requirepass hunter2'; }
s_expected()   { sub redis/streams/conf/expected-config.txt 's/^appendfsync everysec/appendfsync always/'; }
s_tmpfs()      { sub $S_DC 's/type: volume/type: tmpfs/'; }
s_capdrop()    { sub $S_DC 's/cap_drop: \[ALL\]/cap_add: [NET_ADMIN]/'; }
s_root()       { sub $S_DC 's/user: "\$\{STREAMS_UID:-999\}:/user: "0:/'; }
s_ports()      { after $S_DC '^    restart:' '    ports: ["0.0.0.0:6379:6379"]'; }
s_env()        { after $S_DC '^    restart:' '    environment: [REDIS_PASSWORD=hunter2]'; }
s_pids()       { sub $S_DC '/pids_limit/d'; }
s_sharedvol()  { sub $S_DC 's/streamsdata/valkeydata/g'; }
s_aclfile()    { sub $S_DC 's|\.\./secrets/streams\.acl|../secrets/users.acl|'; }
s_defon()      { sub $S_ACL 's/^user default off/user default on nopass/'; }
s_plainpw()    { sub $S_ACL '/^user producer /s/#__PRODUCER_SHA256__/>hunter2/'; }
s_selector()   { sub $S_ACL '/^user producer /s/$/ (+xdel ~q:*)/'; }
s_selector2()  { sub $S_ACL '/^user consumer /s/$/ (~other:* +@all)/'; }
s_quote()      { sub $S_ACL '/^user producer /s/$/ "+xdel"/'; }
s_quote2()     { sub $S_ACL "/^user janitor /s/\$/ '+del'/"; }
s_category()   { sub $S_ACL '/^user producer /s/ -@all/ -@all +@write/'; }
s_xdelprod()   { sub $S_ACL '/^user producer /s/$/ +xdel/'; }
s_xtrimcons()  { sub $S_ACL '/^user consumer /s/$/ +xtrim/'; }
s_delcons()    { sub $S_ACL '/^user consumer /s/$/ +del/'; }
s_xgroupcons() { sub $S_ACL '/^user consumer /s/$/ +xgroup|destroy/'; }
s_janxadd()    { sub $S_ACL '/^user janitor /s/$/ +xadd/'; }
s_jannotrim()  { sub $S_ACL '/^user janitor /s/ \+xtrim//'; }
s_prodnoadd()  { sub $S_ACL '/^user producer /s/ \+xadd//'; }
s_monxadd()    { sub $S_ACL '/^user monitor /s/$/ +xadd/'; }
s_nobase()     { sub $S_ACL '/^user producer /s/ \+hello//'; }
s_prodkeys()   { sub $S_ACL '/^user producer /s/ ~q:\*/ ~*/'; }
s_conskeys()   { sub $S_ACL '/^user consumer /s/ ~dlq:\*//'; }
s_jankeys()    { sub $S_ACL '/^user janitor /s/ ~q:\*/ ~dlq:*/'; }
s_monrw()      { sub $S_ACL '/^user monitor /s/%R~q:\*/%RW~q:*/'; }
s_chan()       { sub $S_ACL '/^user producer /s/$/ \&*/'; }
s_nochan()     { sub $S_ACL '/^user janitor /s/ resetchannels//'; }
s_order()      { sub $S_ACL '/^user producer /s/ -@all \+xadd/ +xadd -@all/'; }
s_noall()      { sub $S_ACL '/^user producer /s/ -@all//'; }
s_rogue()      { after $S_ACL '^user janitor ' 'user rogue on #__ROGUE_SHA256__ ~q:* resetchannels -@all +xadd'; }
s_off()        { sub $S_ACL '/^user janitor /s/ on / off /'; }
s_defgrant()   { sub $S_ACL 's/^user default off$/user default off +@all ~*/'; }
s_gen()        { sub redis/streams/bootstrap/gen-streams-acl.sh 's/for u in producer consumer janitor monitor admin/for u in producer consumer monitor admin/'; }
s_plainexp()   { sub $S_OB 's|rediss://|redis://|'; }
s_skiptls()    { sub $S_OB 's|--tls-ca-cert-file=/run/secrets/tls_ca|--skip-tls-verification|'; }
s_scan()       { sub $S_OB 's|--check-single-streams=|--check-streams=|'; }
s_metric()     { sub redis/observability/alerts/streams.rules.yml 's/expr: redis_up\{job="valkey-streams"\} == 0/expr: redis_up{job="valkey-streams"} == 0 or redis_unlisted_total > 1/'; }
s_orphan()     { addf redis/streams/observability/required-metrics.txt "$(cat "$ROOT/redis/streams/observability/required-metrics.txt")
redis_orphan_total                        # no alert and no dashboard note"; }
s_runbook()    { sub redis/streams/observability/RUNBOOK.md 's/^## StreamsDeadLetters/## Something else/'; }
s_alerttest()  { sub redis/observability/alerts/streams.rules.test.yml 's/alertname: StreamsPendingStuck/alertname: StreamsPendingStuckX/'; }
s_alertgone()  { sub redis/observability/alerts/streams.rules.yml 's/- alert: StreamsAofUnhealthy/- alert: StreamsAofRenamed/'; }
s_anchor()     { sub redis/observability/alerts/streams.rules.yml 's/runbook_anchor: "streamsdown"/runbook_anchor: "elsewhere"/'; }
s_maxlen()     { sub redis/streams/client/streamq.py 's/"MINID", b\)/"MAXLEN", 3)/'; }
s_xdelclient() { sub redis/streams/client/streamq.py 's/^class Janitor:/XD = "XDEL"\n\nclass Janitor:/'; }
s_nomk()       { sub redis/streams/client/streamq.py 's/"XADD", stream, "NOMKSTREAM"/"XADD", stream/'; }
s_rdnotdone()  { sub redis/streams/README.md 's/^## Not done/## Later/'; }
s_rdfsync()    { sub redis/streams/README.md 's/appendfsync/fsyncpolicy/g'; }
s_clientdoc()  { sub redis/streams/CLIENT.md 's/XAUTOCLAIM/XCLAIMALL/g'; }
s_nofile()     { rm -f "$D/redis/streams/CLIENT.md"; touch_ redis/streams/CLIENT.md; }
mut "streams: compose image != lock"          STREAMS-PIN        s_pin
mut "streams: exporter image != lock"         STREAMS-PIN        s_pinexp
mut "streams: appendonly no"                  STREAMS-PERSIST    s_aof
mut "streams: appendfsync no"                 STREAMS-PERSIST    s_fsyncno
mut "streams: no-appendfsync-on-rewrite yes"  STREAMS-PERSIST    s_rewrite
mut "streams: eviction policy"                STREAMS-POLICY     s_policy
mut "streams: plaintext port"                 STREAMS-CONF       s_port
mut "streams: requirepass in conf"            STREAMS-CONF       s_reqpass
mut "streams: expected-config drifts"         STREAMS-CONF       s_expected
mut "streams: tmpfs on the queue"             STREAMS-VOLUME     s_tmpfs
mut "streams: shares the cache volume"        STREAMS-VOLUME     s_sharedvol
mut "streams: uses the cache ACL file"        STREAMS-ACLFILE    s_aclfile
mut "streams: cap_drop removed"               STREAMS-COMPOSE    s_capdrop
mut "streams: runs as root"                   STREAMS-COMPOSE    s_root
mut "streams: published port"                 STREAMS-COMPOSE    s_ports
mut "streams: password in environment"        STREAMS-COMPOSE    s_env
mut "streams: pids_limit removed"             STREAMS-COMPOSE    s_pids
mut "streams: default user on nopass"         STREAMS-ACL-DEFAULT s_defon
mut "streams: default user carries grants"    STREAMS-ACL-DEFAULT s_defgrant
mut "streams: plaintext >password"            STREAMS-ACL-NOPASS s_plainpw
mut "streams: parenthesised selector (producer)" STREAMS-ACL-SELECTOR s_selector
mut "streams: parenthesised selector (consumer, spaced)" STREAMS-ACL-SELECTOR s_selector2
mut "streams: double-quoted token"            STREAMS-ACL-QUOTE  s_quote
mut "streams: single-quoted token"            STREAMS-ACL-QUOTE  s_quote2
mut "streams: +@write category"               STREAMS-ACL-CATEGORY s_category
mut "streams: producer +xdel"                 STREAMS-ACL-DESTROY s_xdelprod
mut "streams: consumer +xtrim"                STREAMS-ACL-DESTROY s_xtrimcons
mut "streams: consumer +del"                  STREAMS-ACL-DESTROY s_delcons
mut "streams: consumer +xgroup|destroy"       STREAMS-ACL-DESTROY s_xgroupcons
mut "streams: janitor +xadd"                  STREAMS-ACL-CMD    s_janxadd
mut "streams: janitor loses +xtrim"           STREAMS-ACL-CMD    s_jannotrim
mut "streams: producer loses +xadd"           STREAMS-ACL-CMD    s_prodnoadd
mut "streams: monitor +xadd"                  STREAMS-ACL-CMD    s_monxadd
mut "streams: producer loses +hello"          STREAMS-ACL-CMD    s_nobase
mut "streams: producer key pattern ~*"        STREAMS-ACL-KEYS   s_prodkeys
mut "streams: consumer loses ~dlq:*"          STREAMS-ACL-KEYS   s_conskeys
mut "streams: janitor on dlq:* only"          STREAMS-ACL-KEYS   s_jankeys
mut "streams: monitor %RW~"                   STREAMS-ACL-KEYS   s_monrw
mut "streams: producer channel access"        STREAMS-ACL-CHANNEL s_chan
mut "streams: janitor loses resetchannels"    STREAMS-ACL-CHANNEL s_nochan
mut "streams: command before -@all"           STREAMS-ACL-ORDER  s_order
mut "streams: producer without -@all"         STREAMS-ACL-ORDER  s_noall
mut "streams: extra user"                     STREAMS-ACL-USERS  s_rogue
mut "streams: janitor user off"               STREAMS-ACL-ON     s_off
mut "streams: gen script drops a user"        STREAMS-GENACL     s_gen
mut "streams: exporter plaintext redis://"    STREAMS-EXPORTER   s_plainexp
mut "streams: exporter --skip-tls-verification" STREAMS-EXPORTER s_skiptls
mut "streams: exporter key scan"              STREAMS-EXPORTER   s_scan
mut "streams: alert uses unlisted metric"     STREAMS-OBS        s_metric
mut "streams: required metric nobody uses"    STREAMS-OBS        s_orphan
mut "streams: runbook section missing"        STREAMS-OBS        s_runbook
mut "streams: alert without a promtool case"  STREAMS-OBS        s_alerttest
mut "streams: required alert renamed away"    STREAMS-OBS        s_alertgone
mut "streams: runbook_anchor drifts"          STREAMS-OBS        s_anchor
mut "streams: janitor trims by MAXLEN"        STREAMS-CLIENT     s_maxlen
mut "streams: client names XDEL"              STREAMS-CLIENT     s_xdelclient
mut "streams: producer without NOMKSTREAM"    STREAMS-CLIENT     s_nomk
mut "streams: README loses Not done"          STREAMS-DOC        s_rdnotdone
mut "streams: README loses the fsync policy"  STREAMS-DOC        s_rdfsync
mut "streams: CLIENT.md loses XAUTOCLAIM"     STREAMS-DOC        s_clientdoc
mut "streams: CLIENT.md missing"              STREAMS-FILE       s_nofile
# honest variants: spellings and choices the rules must accept
g_always()     { sub $S_CONF 's/^appendfsync everysec/appendfsync always/'; sub redis/streams/conf/expected-config.txt 's/^appendfsync everysec/appendfsync always/'; }
g_upper()      { sub $S_ACL '/^user producer /s/ \+xadd/ +XADD/'; }
g_order()      { sub $S_ACL '/^user consumer /s/ \+xack / /; /^user consumer /s/$/ +xack/'; }
g_comment()    { after $S_ACL '^user default' '# a comment line between users'; }
gmut "streams: appendfsync always (the stricter policy)"   g_always
gmut "streams: upper-case command token +XADD"             g_upper
gmut "streams: grants in another order"                    g_order
gmut "streams: comment between users"                      g_comment

[ -z "$CNT" ] || { echo "would run: $((n + 1)) ok"; exit 0; }   # every mut call + the bogus-selector case
n=$((n+1)); o="$(CACHE_CHECK_ONLY=bogus bash "$CHECK" ${MANI:+"$MANI"} "$D" 2>&1)"; rc=$?
if [ $rc -eq 2 ]; then red=$((red+1)); echo "RED      unknown CACHE_CHECK_ONLY=bogus -> rc 2"; else bad=$((bad+1)); echo "NOT-RED  unknown CACHE_CHECK_ONLY (rc=$rc)"; fi
echo "cache-selftest: $red ok (mutations RED of $n), not-red/vacuous $bad"
[ "$bad" = 0 ] && [ "$red" = "$n" ]
