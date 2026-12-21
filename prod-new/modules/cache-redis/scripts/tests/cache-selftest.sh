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
# POOL. The cases are independent but share ONE mutable tree, so the pool is a set of whole-script workers, each with its OWN scratch copy: worker w
# of W runs the cases whose position among the matched cases (idx) satisfies idx % W == w, writes each case's lines to $CS_OUT/<idx>.txt and its tally to
# $CS_OUT/tally.<w>; the parent runs the control once, then prints the case files in idx order (the serial order) and the same summary. SELFTEST_JOBS=<W> (default 2;
# 1 = the old serial run, byte for byte). The count hook and SELFTEST_ONLY see every case in both modes.
W=${SELFTEST_JOBS:-2}; case $W in '' | *[!0-9]* | 0) W=2 ;; esac
CSW=${CS_WORKER:-}; idx=0
mine() { idx=$((idx+1)); [ -z "$CSW" ] || [ $((idx % W)) = "$CSW" ]; }   # after sel: is this matched case mine?
say() { if [ -n "$CSW" ]; then printf '%s\n' "$1" >> "$CS_OUT/$(printf '%05d' "$idx").txt"; else printf '%s\n' "$1"; fi; }
finish() {
  if [ -n "${SELFTEST_ONLY:-}" ] && [ "$n" = 0 ]; then echo "cache-selftest: SELFTEST_ONLY='$SELFTEST_ONLY' matched no case"; exit 1; fi
  # the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as this run registered (the filtered run skips it:
  # its n is a subset), and every case must have been RED/ok once; this case counts itself in both modes
  if [ -z "${SELFTEST_ONLY:-}" ]; then
    n=$((n+1)); hook="$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')"
    if [ "$hook" = "$n" ] && [ $((red+bad+1)) = "$n" ]; then red=$((red+1)); echo "RED      selftest-count: the count hook equals this run, every case reported once"
    else bad=$((bad+1)); echo "NOT-RED  selftest-count: hook says '$hook', this run registered $n, reported $((red+bad))"; fi
  fi
  echo "cache-selftest: $red ok (mutations RED of $n), not-red/vacuous $bad"
  [ "$bad" = 0 ] && [ "$red" = "$n" ]
}

# ONE shared tree; a mutation edits files in it, the files it touched are restored from the real
# module after each run (no per-mutant copy of the tree).
D="$S/w"; mkdir -p "$D"; cp -R "$ROOT/redis" "$ROOT/scripts" "$D/"; [ -z "$MANI" ] || cp "$ROOT/module.json" "$D/"
TOUCHED=""
touch_() { TOUCHED="$TOUCHED $1"; }
sub()   { local f="$D/$1"; touch_ "$1"; sed -E "$2" "$f" > "$f.new" && mv "$f.new" "$f"; }       # sub <file> <sed expr>
after() { local f="$D/$1"; touch_ "$1"; awk -v pat="$2" -v txt="$3" '{print} $0 ~ pat && !done {print txt; done=1}' "$f" > "$f.new" && mv "$f.new" "$f"; }
delf()  { touch_ "$1"; rm -f "$D/$1"; }
addf()  { touch_ "$1"; mkdir -p "$(dirname "$D/$1")"; printf '%s\n' "$2" > "$D/$1"; }
restore() { local f; for f in $TOUCHED; do if [ -f "$ROOT/$f" ]; then cp "$ROOT/$f" "$D/$f"; else rm -f "$D/$f"; fi; done; TOUCHED=""; }

# control: same copy procedure, no change
# SELFTEST_COUNT_ONLY=1: print `would run: N ok` (the number of cases the full run counts as ok, counted by the SAME mut/bmut calls that drive it, with the
# same --manifest gate) and exit before any case executes; the repo-side guard compares it with the assembled run. Unset, nothing here changes.
CNT=${SELFTEST_COUNT_ONLY:-}
if [ -z "$CNT" ] && [ -z "$CSW" ]; then
out="$(bash "$CHECK" ${MANI:+"$MANI"} "$D" 2>&1)"; rc=$?
if [ $rc -ne 0 ] || ! printf '%s' "$out" | grep -q '^cache-check: OK'; then echo "CONTROL RED (fix the module first):"; printf '%s\n' "$out" | head -n 15; exit 1; fi
echo "control: GREEN ($(printf '%s' "$out" | tail -n 1))"
fi
if [ -z "$CNT" ] && [ -z "$CSW" ] && [ "$W" -gt 1 ]; then
  CS_OUT="$S/out"; mkdir -p "$CS_OUT"; export CS_OUT; wp=(); w=0
  while [ "$w" -lt "$W" ]; do CS_WORKER=$w SELFTEST_JOBS=$W bash "${BASH_SOURCE[0]}" > "$CS_OUT/w$w.log" 2>&1 < /dev/null & wp+=("$!"); w=$((w+1)); done
  for p in ${wp[@]+"${wp[@]}"}; do wait "$p"; done
  for f in "$CS_OUT"/[0-9]*.txt; do [ -e "$f" ] && cat "$f"; done
  for ((w = 0; w < W; w++)); do
    if read -r tn tr tb < "$CS_OUT/tally.$w" 2> /dev/null; then n=$((n+tn)); red=$((red+tr)); bad=$((bad+tb))
    else bad=$((bad+1)); echo "WORKER $w ended without a tally: $(tail -n 3 "$CS_OUT/w$w.log" | tr '\n' '|' | cut -c1-200)"; fi
  done
  finish; exit $?
fi

# SELFTEST_ONLY=<regex> runs only the cases whose "<TAG-or-SECTION> <label>" text matches and FAILS when it matches none
# (a partition: the repo's goal is under 110 s whole in CI). The count hook ignores it: it counts every case.
sel() { [ -z "${SELFTEST_ONLY:-}" ] || [[ "$1" =~ $SELFTEST_ONLY ]]; }
mut() { # mut <name> <TAG> <mutation function name> [env assignment]
  n=$((n+1)); [ -z "$CNT" ] || return 0; sel "$2 $1" && mine || { n=$((n-1)); return 0; }; TOUCHED=""
  "$3"
  local changed=0 f
  for f in $TOUCHED; do { [ -f "$ROOT/$f" ] && cmp -s "$ROOT/$f" "$D/$f"; } || changed=1; done
  if [ "$changed" = 0 ] && [ -z "${4:-}" ]; then
    bad=$((bad+1)); say "VACUOUS  $1 (the patch changed nothing)"; restore; return
  fi
  local o rc
  local sec
  case "$2" in STREAMS*) sec=streams;; CRED*) sec=cred;; PIN*) sec=pin;; CONF*) sec=conf;; ACL*) sec=acl;; FUNC*) sec=func;; COMPOSE*) sec=compose;; DURABLE*) sec=durable;; EXPORTER*) sec=exporter;; OBS*) sec=obs;; SEC*) sec=sec;; DOC*|MAKE*) sec=docs;; MANIFEST*) sec=manifest;; *) sec="";; esac
  local tg=""; [ "$sec" != streams ] || tg=$2   # the streams section runs only the rule group of the mutant's tag
  o="$(env ${4:-X=1} CACHE_CHECK_ONLY="$sec" CACHE_CHECK_TAG="$tg" bash "$CHECK" ${MANI:+"$MANI"} "$D" 2>&1)"; rc=$?
  restore
  if [ $rc -ne 0 ] && printf '%s' "$o" | grep -q "^FAIL $2:"; then red=$((red+1)); say "RED      $1 -> $(printf '%s' "$o" | grep -m1 "^FAIL $2:" | cut -c1-110)"
  else bad=$((bad+1)); say "NOT-RED  $1 (wanted FAIL $2, rc=$rc, got: $(printf '%s' "$o" | tail -n 2 | tr '\n' '|' | cut -c1-160))"; fi
  [ $rc -ne 0 ] && printf '%s' "$o" | grep -q "^FAIL $2:" && say "MUTATION-RED: $1"
}

gmut() { # gmut <name> <section> <mutation function>: an HONEST variant; the check must stay GREEN (the control of a RED rule)
  n=$((n+1)); [ -z "$CNT" ] || return 0; sel "$(printf '%s' "$2" | tr a-z A-Z) $1" && mine || { n=$((n-1)); return 0; }; TOUCHED=""
  "$3"
  local changed=0 f o rc
  for f in $TOUCHED; do { [ -f "$ROOT/$f" ] && cmp -s "$ROOT/$f" "$D/$f"; } || changed=1; done
  if [ "$changed" = 0 ]; then bad=$((bad+1)); say "VACUOUS  $1 (the patch changed nothing)"; restore; return; fi
  o="$(CACHE_CHECK_ONLY="$2" bash "$CHECK" ${MANI:+"$MANI"} "$D" 2>&1)"; rc=$?
  restore
  if [ $rc -eq 0 ] && printf '%s' "$o" | grep -q '^cache-check: OK'; then red=$((red+1)); say "GREEN    $1"
  else bad=$((bad+1)); say "NOT-GREEN $1 (rc=$rc, got: $(printf '%s' "$o" | head -n 2 | tr '\n' '|' | cut -c1-160))"; fi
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
m_evalraw()    { sub redis/conf/users.acl.example '/^user app /s/$/ +eval/'; }
m_evalro()     { sub redis/conf/users.acl.example '/^user app /s/$/ +eval_ro/'; }
m_evalshaCro() { sub redis/conf/users.acl.example '/^user app /s/$/ +evalsha_ro/'; }
m_scriptload() { sub redis/conf/users.acl.example '/^user app /s/$/ +script|load/'; }
m_funcload()   { sub redis/conf/users.acl.example '/^user app /s/$/ +function|load/'; }
m_funcall()    { sub redis/conf/users.acl.example '/^user app /s/$/ +function/'; }
m_scripting()  { sub redis/conf/users.acl.example '/^user app /s/ \+@string/ +@scripting +@string/'; }
m_fcallro()    { sub redis/conf/users.acl.example '/^user app /s/$/ +fcall_ro|fill_if_lease/'; }
m_fcallbare()  { sub redis/conf/users.acl.example '/^user app /s/ \+fcall\|fill_if_lease \+fcall\|put_if_newer/ +fcall/'; }
m_fcallupper() { sub redis/conf/users.acl.example '/^user app /s/ \+fcall\|fill_if_lease \+fcall\|put_if_newer/ +FCALL/'; }
m_fcallextra() { sub redis/conf/users.acl.example '/^user app /s/$/ +fcall|anything_else/'; }
m_fcallone()   { sub redis/conf/users.acl.example '/^user app /s/ \+fcall\|put_if_newer//'; }
m_fcallnone()  { sub redis/conf/users.acl.example '/^user app /s/ \+fcall\|fill_if_lease \+fcall\|put_if_newer//'; }
m_monfcall()   { sub redis/conf/users.acl.example '/^user monitor /s/$/ +fcall|fill_if_lease/'; }
m_loaderget()  { sub redis/conf/users.acl.example '/^user loader /s/$/ +get/'; }
m_loaderkeys() { sub redis/conf/users.acl.example '/^user loader /s/ resetkeys / ~app:* /'; }
m_loaderall()  { sub redis/conf/users.acl.example '/^user loader /s/$/ +@all/'; }
m_loaderflush(){ sub redis/conf/users.acl.example '/^user loader /s/$/ +function|flush/'; }
m_loadernoload(){ sub redis/conf/users.acl.example '/^user loader /s/ \+function\|load//'; }
m_loadergone() { sub redis/conf/users.acl.example '/^user loader /d'; }
m_loadergen()  { sub redis/bootstrap/gen-acl.sh 's/ admin loader; do/ admin; do/'; }
m_swapfcall()  { sub redis/conf/users.acl.example '/^user app /s/ \+fcall\|fill_if_lease \+fcall\|put_if_newer/ +fcall|put_if_newer +fcall|fill_if_lease/'; }
m_fnmissing()  { sub redis/conf/functions/cacheguards.lua "/register_function\\('put_if_newer'/d"; }
m_fnextra()    { addf redis/conf/functions/cacheguards.lua "$(cat "$ROOT/redis/conf/functions/cacheguards.lua")
redis.register_function('evil', function() return 1 end)"; }
m_fnname()     { sub redis/conf/functions/cacheguards.lua '1s/.*/#!lua name=other/'; }
m_fnflush()    { sub redis/conf/functions/cacheguards.lua "s/redis.call\\('GET', keys\\[2\\]\\)/redis.call('FLUSHALL')/"; }
m_fndyn()      { sub redis/conf/functions/cacheguards.lua "s/redis.call\\('GET', keys\\[2\\]\\)/redis.call(args[1], keys[2])/"; }
m_fnpcall()    { sub redis/conf/functions/cacheguards.lua "s/redis.call\\('GET', keys\\[2\\]\\)/redis.pcall('CONFIG', 'GET', '*')/"; }
m_fnload()     { sub redis/conf/functions/cacheguards.lua "s/local function canonical\\(s\\)/local f = loadstring\\('return 1'\\)\\nlocal function canonical(s)/"; }
m_fnnopx()     { sub redis/conf/functions/cacheguards.lua "s/, 'PX', ttl\\)/)/"; }
m_fnnoexp()    { sub redis/conf/functions/cacheguards.lua "s/redis.call\\('PEXPIRE', keys\\[1\\], ttl\\)/redis.call('GET', keys[1])/"; }
m_fncomment()  { sub redis/conf/functions/cacheguards.lua "s/^-- Canonical non-negative decimal.*/-- redis.call('FLUSHALL') and loadstring are NOT used here (a comment, never code)/"; }
m_fnspace()    { sub redis/conf/functions/cacheguards.lua "s/redis.call\\('GET', keys\\[2\\]\\)/redis.call( 'GET', keys[2] )/"; }
m_fnfile()     { delf redis/conf/functions/cacheguards.lua; }
m_loadfile()   { delf redis/bootstrap/load-functions.sh; }
m_clientfile() { delf redis/CLIENT.md; }
m_nofunctions(){ sub redis/compose.yml 's/^  functions:/  funcs:/'; }
m_fnroot()     { sub redis/compose.yml '/^  functions:/,/^secrets:/s/user: "\$\{CACHE_UID:-999\}/user: "0/'; }
m_fnrw()       { sub redis/compose.yml '/^  functions:/,/^secrets:/s/read_only: true/read_only: false/'; }
m_fncap()      { sub redis/compose.yml '/^  functions:/,/^secrets:/s/cap_drop: \[ALL\]/cap_add: [NET_ADMIN]/'; }
m_fnnonp()     { sub redis/compose.yml '/^  functions:/,/^secrets:/s/no-new-privileges:true/no-new-privileges:false/'; }
m_fnimage()    { sub redis/compose.yml '/^  functions:/,/^secrets:/s|9\.2\.1-alpine@|9.2.0-alpine@|'; }
m_readmeguard(){ sub redis/README.md 's/cacheguards/cacheguardz/g'; }
m_readmeold()  { sub redis/README.md 's/^## Not done$/`app` has no MULTI\/EXEC\/WATCH: nothing in the cache-aside patterns needs them.\n\n## Not done/'; }
m_notdone()    { sub redis/README.md 's/^## Not done$/## Later/'; }
m_clientlink() { sub redis/CLIENT.md 's/contracts\/swr\.md/contracts\/swrx.md/'; }
m_clientfail() { sub redis/CLIENT.md 's/[Ff]ail open/give up/g'; }
m_clientfn()   { sub redis/CLIENT.md 's/put_if_newer/put_x/g'; }
m_selall()     { sub redis/conf/users.acl.example '/^user app /s/$/ (~app:* +@all)/'; }
m_selfcall()   { sub redis/conf/users.acl.example '/^user app /s/$/ (~app:* +fcall)/'; }
m_selscript()  { sub redis/conf/users.acl.example '/^user app /s/$/ (~app:* +@scripting)/'; }
m_selspaced()  { sub redis/conf/users.acl.example '/^user app /s/$/ ( ~app:* +eval )/'; }
m_selmon()     { sub redis/conf/users.acl.example '/^user monitor /s/$/ (~* +@all)/'; }
m_selloader()  { sub redis/conf/users.acl.example '/^user loader /s/$/ (~app:* +get)/'; }
m_fnspace1()   { sub redis/conf/functions/cacheguards.lua "s/redis.call\\('GET', keys\\[2\\]\\)/redis.call ('FLUSHALL')/"; }
m_fnbare()     { sub redis/conf/functions/cacheguards.lua "s/redis.call\\('GET', keys\\[2\\]\\)/redis.call'FLUSHALL'/"; }
m_fndq()       { sub redis/conf/functions/cacheguards.lua "s/redis.call\\('GET', keys\\[2\\]\\)/redis.call(\"FLUSHALL\")/"; }
m_fndqok()     { sub redis/conf/functions/cacheguards.lua "s/redis.call\\('GET', keys\\[2\\]\\)/redis.call(\"GET\", keys[2])/"; }
m_qdapp()      { sub redis/conf/users.acl.example '/^user app /s/$/ "+eval"/'; }
m_qsapp()      { sub redis/conf/users.acl.example "/^user app /s/\$/ '+eval'/"; }
m_qdmon()      { sub redis/conf/users.acl.example '/^user monitor /s/$/ "+eval"/'; }
m_qsmon()      { sub redis/conf/users.acl.example "/^user monitor /s/\$/ '+eval'/"; }
m_qdloader()   { sub redis/conf/users.acl.example '/^user loader /s/$/ "+get"/'; }
m_qsloader()   { sub redis/conf/users.acl.example "/^user loader /s/\$/ '+get'/"; }
m_qdkeys()     { sub redis/conf/users.acl.example '/^user app /s/ ~app:\*/ "~*"/'; }
m_ports()      { after redis/compose.yml '^    restart:' '    ports: ["0.0.0.0:6379:6379"]'; }
m_capdrop()    { sub redis/compose.yml 's/cap_drop: \[ALL\]/cap_add: [NET_ADMIN]/'; }
m_readonly()   { sub redis/compose.yml 's/read_only: true/read_only: false/'; }
m_health()     { sub redis/compose.yml 's/^    healthcheck:/    xhealthcheck:/'; }
m_root()       { sub redis/compose.yml 's/user: "\$\{CACHE_UID:-999\}:/user: "0:/'; }
m_cred_hc()    { sub redis/compose.yml 's#printf "AUTH monitor %s\\nPING\\n" "\$\$\(cat /run/secrets/monitor_password\)" \|#VALKEYCLI_AUTH="$$(cat /run/secrets/monitor_password)" #'; }
m_cred_load()  { after redis/bootstrap/load-functions.sh '^once=' 'REDISCLI_AUTH="$(cat /run/secrets/loader_password)" valkey-cli PING'; }
m_cred_a()     { after redis/bootstrap/load-functions.sh '^once=' 'valkey-cli --tls -a hunter2 PING'; }
m_cred_live()  { after scripts/cache-live.sh '^set -' 'docker exec -e VALKEYCLI_AUTH="$(cat "$S/pw")" "$CT" valkey-cli PING'; }
m_cred_exp()   { sub redis/compose.observability.yml 's|export REDIS_PASSWORD="\$\$\(cat /run/secrets/monitor_password\)";|export REDIS_PASSWORD=hunter2;|'; }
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
mut "healthcheck passes the password in VALKEYCLI_AUTH"   CRED-ENV  m_cred_hc
mut "load-functions sets REDISCLI_AUTH"                    CRED-ENV  m_cred_load
mut "valkey-cli -a <password> in a shipped script"         CRED-ENV  m_cred_a
mut "live lane docker exec -e VALKEYCLI_AUTH"              CRED-ENV  m_cred_live
mut "exporter wrapper exports a literal password"          CRED-ENV  m_cred_exp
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
mut "app +eval"                        ACL-DANGEROUS   m_evalraw
mut "app +eval_ro"                     ACL-DANGEROUS   m_evalro
mut "app +evalsha_ro"                  ACL-DANGEROUS   m_evalshaCro
mut "app +script|load"                 ACL-DANGEROUS   m_scriptload
mut "app +function|load (own library)" ACL-DANGEROUS   m_funcload
mut "app +function (all management)"   ACL-DANGEROUS   m_funcall
mut "app +@scripting"                  ACL-DANGEROUS   m_scripting
mut "app +fcall_ro|fill_if_lease"      ACL-DANGEROUS   m_fcallro
mut "app bare +fcall (every function)" ACL-FCALL       m_fcallbare
mut "app bare +FCALL (upper case)"     ACL-FCALL       m_fcallupper
mut "app may call another function"    ACL-FCALL       m_fcallextra
mut "app cannot call put_if_newer"     ACL-FCALL       m_fcallone
mut "app cannot call either function"  ACL-FCALL       m_fcallnone
mut "monitor +fcall|fill_if_lease"     ACL-DANGEROUS   m_monfcall
mut "loader may GET"                   ACL-LOADER      m_loaderget
mut "loader gets a key pattern"        ACL-LOADER      m_loaderkeys
mut "loader +@all"                     ACL-LOADER      m_loaderall
mut "loader +function|flush"           ACL-LOADER      m_loaderflush
mut "loader cannot FUNCTION LOAD"      ACL-LOADER      m_loadernoload
mut "loader user removed"              ACL-LOADER      m_loadergone
mut "gen-acl does not render loader"   ACL-LOADER      m_loadergen
mut "function put_if_newer not registered" FUNC-MISSING m_fnmissing
mut "an extra function registered"     FUNC-MISSING    m_fnextra
mut "library renamed"                  FUNC-MISSING    m_fnname
mut "function runs FLUSHALL"           FUNC-CMD        m_fnflush
mut "function runs a dynamic command"  FUNC-CMD        m_fndyn
mut "function runs redis.pcall CONFIG" FUNC-CMD        m_fnpcall
mut "function uses loadstring"         FUNC-CMD        m_fnload
mut "fill SET without PX"              FUNC-TTL        m_fnnopx
mut "put_if_newer sets no TTL"         FUNC-TTL        m_fnnoexp
mut "functions file deleted"           FILE            m_fnfile
mut "loader script deleted"            FILE            m_loadfile
mut "CLIENT.md deleted"                FILE            m_clientfile
mut "functions service renamed away"   COMPOSE-FUNCTIONS m_nofunctions
mut "functions service as root"        COMPOSE-HARDEN  m_fnroot
mut "functions service writable"       COMPOSE-HARDEN  m_fnrw
mut "functions service gains a cap"    COMPOSE-HARDEN  m_fncap
mut "functions service may escalate"   COMPOSE-HARDEN  m_fnnonp
mut "functions image != lock"          PIN-COMPOSE     m_fnimage
mut "README loses cacheguards"         DOC-GUARDS      m_readmeguard
mut "README says again no scripts"     DOC-GUARDS      m_readmeold
mut "README loses Not done"            DOC-NOTDONE     m_notdone
mut "CLIENT.md drops a contract link"  DOC-CLIENT      m_clientlink
mut "CLIENT.md loses fail open"        DOC-CLIENT      m_clientfail
mut "CLIENT.md loses put_if_newer"     DOC-CLIENT      m_clientfn
mut "app selector (~app:* +@all)"      ACL-SELECTOR    m_selall
mut "app selector (~app:* +fcall)"     ACL-SELECTOR    m_selfcall
mut "app selector (~app:* +@scripting)" ACL-SELECTOR   m_selscript
mut "app selector written with spaces" ACL-SELECTOR    m_selspaced
mut "monitor selector"                 ACL-SELECTOR    m_selmon
mut "loader selector"                  ACL-SELECTOR    m_selloader
mut "function runs redis.call ('FLUSHALL')" FUNC-CMD   m_fnspace1
mut "function runs redis.call'FLUSHALL'" FUNC-CMD      m_fnbare
mut "function runs redis.call(\"FLUSHALL\")" FUNC-CMD   m_fndq
gmut "control: double-quoted redis.call(\"GET\", ...)" func m_fndqok
mut "app \"+eval\" (double-quoted token)" ACL-QUOTE    m_qdapp
mut "app '+eval' (single-quoted token)" ACL-QUOTE    m_qsapp
mut "monitor \"+eval\""                 ACL-QUOTE    m_qdmon
mut "monitor '+eval'"                   ACL-QUOTE    m_qsmon
mut "loader \"+get\""                   ACL-QUOTE    m_qdloader
mut "loader '+get'"                     ACL-QUOTE    m_qsloader
mut "app key pattern \"~*\" quoted"     ACL-QUOTE    m_qdkeys
gmut "control: the two +fcall grants in the other order" acl m_swapfcall
gmut "control: a comment that names FLUSHALL and loadstring" func m_fncomment
gmut "control: redis.call( 'GET', ... ) with spaces" func m_fnspace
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
s_jandestroy() { sub $S_ACL '/^user janitor /s/$/ +xgroup|destroy/'; }
s_jansetid()   { sub $S_ACL '/^user janitor /s/$/ +xgroup|setid/'; }
s_jancreate()  { sub $S_ACL '/^user janitor /s/$/ +xgroup|create/'; }
s_jangroupall() { sub $S_ACL '/^user janitor /s/ \+xgroup\|delconsumer/ +xgroup/'; }
s_jannosweep() { sub $S_ACL '/^user janitor /s/ \+xgroup\|delconsumer//'; }
s_floorval()   { sub redis/streams/client/streamq.py 's/^SWEEP_FLOOR_MS = 60000/SWEEP_FLOOR_MS = 6000/'; }
s_floorchk()   { sub redis/streams/client/streamq.py 's/if idle_ms < floor and not self\._floor_override:/if False:/'; }
s_floorclaim() { sub redis/streams/client/streamq.py 's/floor = max\(SWEEP_FLOOR_MS, 10 \* self\.claim_min_idle_ms\)/floor = SWEEP_FLOOR_MS/'; }
s_floorpub()   { sub redis/streams/client/streamq.py 's/idle_ms=DEFAULT_SWEEP_IDLE_MS, _before_call=None/idle_ms=DEFAULT_SWEEP_IDLE_MS, floor=0, _before_call=None/'; }
s_fnpend()     { sub redis/streams/conf/functions/streamguards.lua "s/if r\.pending > 0 then return 'pending' end//"; }
s_fnidle()     { sub redis/streams/conf/functions/streamguards.lua "s/if r\.idle < min_idle then return 'idle' end//"; }
s_fnmulti()    { sub redis/streams/conf/functions/streamguards.lua "s/^redis.register_function\('sweep_consumer', sweep_consumer\)/redis.register_function('sweep_consumer', sweep_consumer)\nredis.register_function('sweep_all', sweep_consumer)/"; }
s_fnverdrift() { sub redis/streams/conf/functions/streamguards.lua 's/^local LIB_VERSION = 2/local LIB_VERSION = 3/'; }
s_fnnover()    { sub redis/streams/conf/functions/streamguards.lua "/register_function\('streamguards_version'/d"; }
s_janvernoacl() { sub $S_ACL '/^user janitor /s/ \+fcall\|streamguards_version//'; }
s_ensurelate() { sub redis/streams/client/streamq.py '/^        self\.ensure_library\(\)  /d'; }
s_vernocmp()   { sub redis/streams/client/streamq.py 's/if have == LIB_VERSION:/if have is not None:/'; }
s_swalert()    { sub redis/observability/alerts/streams.rules.yml 's/alert: StreamsSweepStale$/alert: StreamsSweepGone/'; }
s_swnofor()    { sub redis/observability/alerts/streams.rules.yml '/alert: StreamsSweepStale$/,/runbook_anchor/{/for: 10m/d;}'; }
s_swnoabsent() { sub redis/observability/alerts/streams.rules.yml 's/ or absent\(streams_janitor_sweep_last_success_timestamp_seconds[^)]*\)\)?//'; }
s_swnosev()    { sub redis/observability/alerts/streams.rules.yml '/alert: StreamsSweepStale$/,/runbook_anchor/{/severity:/d;}'; }
s_swnocase()   { sub redis/observability/alerts/streams.rules.test.yml 's/alertname: StreamsSweepStale$/alertname: StreamsSweepStaleX/'; }
s_swnoquiet()  { sub redis/observability/alerts/streams.rules.test.yml '/alertname: StreamsSweepStale$/{n;s/exp_alerts: \[\]/exp_alerts:\n          - exp_labels: {severity: warning}/;}'; }
s_swnorun()    { sub redis/streams/observability/RUNBOOK.md 's/^## StreamsSweepStale/## StreamsSweepStaleGone/'; }
s_swghost()    { printf 'streams_janitor_ghost_total   # dashboard-only\n' >> "$D/redis/streams/observability/required-metrics-janitor.txt"; touch_ redis/streams/observability/required-metrics-janitor.txt; }
s_swunlisted() { sub redis/streams/observability/required-metrics-janitor.txt '/^streams_janitor_sweep_last_success_timestamp_seconds/d'; }
s_swnofail()   { sub redis/streams/client/streamq.py '/^                self\.metrics\.failed\(\)/d'; }
s_jdalert()    { sub redis/observability/alerts/streams.rules.yml 's/alert: StreamsSweepJanitorDown$/alert: StreamsSweepJanitorGone/'; }
s_jdexpr()     { sub redis/observability/alerts/streams.rules.yml 's/expr: up\{job="streams-janitor"\} == 0/expr: up{job="streams-janitor"} == 1/'; }
s_jdnofor()    { sub redis/observability/alerts/streams.rules.yml '/alert: StreamsSweepJanitorDown$/,/runbook_anchor/{/for: 10m/d;}'; }
s_jdnoquiet()  { sub redis/observability/alerts/streams.rules.test.yml '/alertname: StreamsSweepJanitorDown$/{n;s/exp_alerts: \[\]/exp_alerts:\n          - exp_labels: {severity: warning}/;}'; }
s_jdnorun()    { sub redis/streams/observability/RUNBOOK.md 's/^## StreamsSweepJanitorDown/## StreamsSweepJanitorGone/'; }
s_vernodown()  { sub redis/streams/client/streamq.py 's/if have is not None and have > LIB_VERSION:/if False:/'; }
s_janfcallgone() { sub $S_ACL '/^user janitor /s/ \+fcall\|sweep_consumer//'; }
s_janfcallbare() { sub $S_ACL '/^user janitor /s/\+fcall\|sweep_consumer/+fcall/'; }
s_janeval()    { sub $S_ACL '/^user janitor /s/$/ +eval/'; }
s_expdrift()   { sub redis/streams/observability/expected-streams.txt 's/^q:jobs$/q:jobs\nq:mail/'; }
s_expflag()    { sub $S_OB 's/--check-single-streams=q:jobs,dlq:jobs/--check-single-streams=dlq:jobs/'; }
s_exphard()    { sub redis/observability/alerts/streams.rules.yml 's/summary: "No series for stream \{\{ \$labels.stream \}\}/summary: "No series for stream q:jobs {{ $labels.stream }}/'; }
s_lagunk()     { sub redis/observability/alerts/streams.rules.yml 's/- alert: StreamsLagUnknown/- alert: StreamsLagUnknownRenamed/'; }
s_lagmetric()  { sub redis/streams/observability/required-metrics.txt '/^redis_stream_group_last_delivered_id/d'; }
s_prodnoadd()  { sub $S_ACL '/^user producer /s/ \+xadd//'; }
s_monxadd()    { sub $S_ACL '/^user monitor /s/$/ +xadd/'; }
s_nobase()     { sub $S_ACL '/^user producer /s/ \+hello//'; }
s_prodkeys()   { sub $S_ACL '/^user producer /s/ ~q:\*/ ~*/'; }
s_conskeys()   { sub $S_ACL '/^user consumer /s/ ~q:\*/ ~q:* ~dlq:*/'; }
s_consxadd()   { sub $S_ACL '/^user consumer /s/$/ +xadd/'; }
s_dlkeys()     { sub $S_ACL '/^user deadletter /s/ ~dlq:\*/ ~q:*/'; }
s_dlxtrim()    { sub $S_ACL '/^user deadletter /s/$/ +xtrim/'; }
s_dlnoadd()    { sub $S_ACL '/^user deadletter /s/ \+xadd//'; }
s_jankeys()    { sub $S_ACL '/^user janitor /s/ ~q:\*/ ~dlq:*/'; }
s_monrw()      { sub $S_ACL '/^user monitor /s/%R~q:\*/%RW~q:*/'; }
s_chan()       { sub $S_ACL '/^user producer /s/$/ \&*/'; }
s_nochan()     { sub $S_ACL '/^user janitor /s/ resetchannels//'; }
s_order()      { sub $S_ACL '/^user producer /s/ -@all \+xadd/ +xadd -@all/'; }
s_noall()      { sub $S_ACL '/^user producer /s/ -@all//'; }
s_rogue()      { after $S_ACL '^user janitor ' 'user rogue on #__ROGUE_SHA256__ ~q:* resetchannels -@all +xadd'; }
s_off()        { sub $S_ACL '/^user janitor /s/ on / off /'; }
s_defgrant()   { sub $S_ACL 's/^user default off$/user default off +@all ~*/'; }
s_gen()        { sub redis/streams/bootstrap/gen-streams-acl.sh 's/for u in producer consumer deadletter janitor monitor admin/for u in producer consumer deadletter monitor admin/'; }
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
s_trunc()      { sub $S_CONF 's/^aof-load-truncated no/aof-load-truncated yes/'; }
s_noack()      { sub redis/streams/client/streamq.py 's/^class Janitor:/NOACK_X = "NOACK"\n\nclass Janitor:/'; }
s_noowner()    { sub redis/streams/client/streamq.py 's/owner != self\.name/owner == self.name/g'; }
s_dedupdoc()   { sub redis/streams/CLIENT.md 's/SAME transaction/same step/g'; }
s_nogroupgone() { sub redis/observability/alerts/streams.rules.yml 's/- alert: StreamsNoGroup/- alert: StreamsNoGroupRenamed/'; }
s_secdoc()    { sub redis/streams/README.md 's/^## Security/## Notes/'; }
s_makeprom()   { sub redis/Makefile 's/streams\.rules\.test\.yml/other.test.yml/'; }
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
mut "streams: sweep floor value lowered below 60 s"   STREAMS-SWEEP-FLOOR s_floorval
mut "streams: sweep floor check removed"              STREAMS-SWEEP-FLOOR s_floorchk
mut "streams: sweep floor ignores the claim min-idle" STREAMS-SWEEP-FLOOR s_floorclaim
mut "streams: sweep floor override as a public parameter" STREAMS-SWEEP-FLOOR s_floorpub
mut "streams: sweep function loses the pending guard" STREAMS-FUNC s_fnpend
mut "streams: sweep function loses the idle guard"    STREAMS-FUNC s_fnidle
mut "streams: sweep library registers a second function" STREAMS-FUNC s_fnmulti
mut "streams: library version differs between the Lua file and the client" STREAMS-FUNC s_fnverdrift
mut "streams: library stops reporting a version"       STREAMS-FUNC s_fnnover
mut "streams: janitor loses +fcall|streamguards_version" STREAMS-FUNC s_janvernoacl
mut "streams: sweep reads the consumer list before the library check" STREAMS-LIBVER s_ensurelate
mut "streams: library presence is accepted without comparing the version" STREAMS-LIBVER s_vernocmp
mut "streams: required alert StreamsSweepStale renamed away" STREAMS-OBS s_swalert
mut "streams: StreamsSweepStale loses its for:"        STREAMS-SWEEPMETRIC s_swnofor
mut "streams: StreamsSweepStale loses its absent() leg" STREAMS-SWEEPMETRIC s_swnoabsent
mut "streams: StreamsSweepStale loses its severity"    STREAMS-SWEEPMETRIC s_swnosev
mut "streams: StreamsSweepStale has no promtool case"  STREAMS-OBS s_swnocase
mut "streams: StreamsSweepStale has no quiet promtool case" STREAMS-SWEEPMETRIC s_swnoquiet
mut "streams: StreamsSweepStale has no RUNBOOK section" STREAMS-OBS s_swnorun
mut "streams: a listed sweep series nothing produces"  STREAMS-SWEEPMETRIC s_swghost
mut "streams: the alert reads a series the list lacks" STREAMS-SWEEPMETRIC s_swunlisted
mut "streams: a failed sweep is not counted"           STREAMS-SWEEPMETRIC s_swnofail
mut "streams: StreamsSweepJanitorDown renamed away"  STREAMS-OBS s_jdalert
mut "streams: StreamsSweepJanitorDown reads the wrong condition" STREAMS-SWEEPMETRIC s_jdexpr
mut "streams: StreamsSweepJanitorDown loses its for:" STREAMS-SWEEPMETRIC s_jdnofor
mut "streams: StreamsSweepJanitorDown has no quiet promtool case" STREAMS-SWEEPMETRIC s_jdnoquiet
mut "streams: StreamsSweepJanitorDown has no RUNBOOK section" STREAMS-OBS s_jdnorun
mut "streams: a newer server library is replaced (downgrade)" STREAMS-LIBVER s_vernodown
mut "streams: janitor loses +fcall|sweep_consumer"    STREAMS-ACL-CMD s_janfcallgone
mut "streams: janitor gets a bare +fcall"             STREAMS-ACL-CMD s_janfcallbare
mut "streams: janitor +eval"                          STREAMS-ACL-DESTROY s_janeval
mut "streams: janitor +xgroup|destroy"        STREAMS-ACL-DESTROY s_jandestroy
mut "streams: janitor +xgroup|setid"          STREAMS-ACL-DESTROY s_jansetid
mut "streams: janitor +xgroup|create"         STREAMS-ACL-DESTROY s_jancreate
mut "streams: janitor +xgroup (every subcommand)" STREAMS-ACL-DESTROY s_jangroupall
mut "streams: janitor loses +xgroup|delconsumer (the sweep)" STREAMS-ACL-CMD s_jannosweep
mut "streams: expected-streams.txt drifts from the alert" STREAMS-EXPECTED s_expdrift
mut "streams: expected stream not in the exporter flag"  STREAMS-EXPECTED s_expflag
mut "streams: absent alert names a stream by hand"       STREAMS-EXPECTED s_exphard
mut "streams: required alert StreamsLagUnknown renamed away" STREAMS-OBS s_lagunk
mut "streams: alert metric last_delivered_id not required"   STREAMS-OBS s_lagmetric
mut "streams: producer loses +xadd"           STREAMS-ACL-CMD    s_prodnoadd
mut "streams: monitor +xadd"                  STREAMS-ACL-CMD    s_monxadd
mut "streams: producer loses +hello"          STREAMS-ACL-CMD    s_nobase
mut "streams: producer key pattern ~*"        STREAMS-ACL-KEYS   s_prodkeys
mut "streams: consumer gains ~dlq:*"           STREAMS-ACL-KEYS   s_conskeys
mut "streams: consumer +xadd (can MAXLEN 0 the queue)" STREAMS-ACL-CMD s_consxadd
mut "streams: deadletter on q:*"              STREAMS-ACL-KEYS   s_dlkeys
mut "streams: deadletter +xtrim"              STREAMS-ACL-DESTROY s_dlxtrim
mut "streams: deadletter loses +xadd"         STREAMS-ACL-CMD    s_dlnoadd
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
mut "streams: aof-load-truncated yes"           STREAMS-PERSIST    s_trunc
mut "streams: client sends NOACK"             STREAMS-CLIENT     s_noack
mut "streams: client drops the ownership check" STREAMS-CLIENT   s_noowner
mut "streams: CLIENT.md loses the dedup transaction rule" STREAMS-DOC s_dedupdoc
mut "streams: required alert StreamsNoGroup renamed away" STREAMS-OBS   s_nogroupgone
mut "streams: README loses the Security section"  STREAMS-DOC        s_secdoc
mut "streams: Makefile verify drops the streams promtool" STREAMS-MAKE s_makeprom
mut "streams: CLIENT.md missing"              STREAMS-FILE       s_nofile
# honest variants: spellings and choices the rules must accept
g_always()     { sub $S_CONF 's/^appendfsync everysec/appendfsync always/'; sub redis/streams/conf/expected-config.txt 's/^appendfsync everysec/appendfsync always/'; }
g_upper()      { sub $S_ACL '/^user producer /s/ \+xadd/ +XADD/'; }
g_order()      { sub $S_ACL '/^user consumer /s/ \+xack / /; /^user consumer /s/$/ +xack/'; }
g_comment()    { after $S_ACL '^user default' '# a comment line between users'; }
gmut "streams: appendfsync always (the stricter policy)"   streams g_always
gmut "streams: upper-case command token +XADD"             streams g_upper
gmut "streams: grants in another order"                    streams g_order
gmut "streams: comment between users"                      streams g_comment

[ -z "$CNT" ] || { echo "would run: $((n + 2)) ok"; exit 0; }   # every mut call + the bogus-selector case + the count-hook case
if sel "MANIFEST unknown CACHE_CHECK_ONLY=bogus" && mine; then
n=$((n+1)); o="$(CACHE_CHECK_ONLY=bogus bash "$CHECK" ${MANI:+"$MANI"} "$D" 2>&1)"; rc=$?
if [ $rc -eq 2 ]; then red=$((red+1)); say "RED      unknown CACHE_CHECK_ONLY=bogus -> rc 2"; else bad=$((bad+1)); say "NOT-RED  unknown CACHE_CHECK_ONLY (rc=$rc)"; fi
fi
if [ -n "$CSW" ]; then echo "$n $red $bad" > "$CS_OUT/tally.$CSW"; exit 0; fi
finish
