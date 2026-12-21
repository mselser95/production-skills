#!/usr/bin/env bash
# nats-selftest.sh - hermetic. Drives scripts/nats-check.sh over the REAL module files and
# over a mutated copy per rule. Each case: copy the tree, require the check GREEN on the
# unmutated copy (the control), apply ONE mutation, require the file actually changed, then
# require RED with the expected rule text. No docker, no network.
set -uo pipefail
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
check=$here/scripts/nats-check.sh
if [ -f "$here/module.json" ]; then MANI=--manifest; echo "manifest cases: run"; else MANI=""; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0   # the repo-side guard reads only the announcement above
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pskl-nats-selftest.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0; k=0
t0=$SECONDS
ok() { pass=$((pass+1)); echo "ok    $1"; }
no() { fail=$((fail+1)); echo "FAIL  $1"; }
# SELFTEST_ONLY=<regex> runs only the cases whose label (the text after `ok   `, without the " RED (...)" tail of a case_) matches, and FAILS when it matches
# none; an unselected case does none of its work. SELFTEST_COUNT_ONLY=1 prints `would run: N ok` (N = every case the full run reports, the filter ignored) and
# exits 0 before any case executes. Every case registers through reg_ and reports exactly once; the last case checks that, and the hook against this run.
CNT=${SELFTEST_COUNT_ONLY:-}; N=0; S=0
sel() { [ -z "${SELFTEST_ONLY:-}" ] || [[ "$1" =~ $SELFTEST_ONLY ]]; }
reg_() { N=$((N+1)); [ -z "$CNT" ] || return 1; sel "$1" || return 1; S=$((S+1)); }

if reg_ "real module: check is green"; then
  out=$(bash "$check" ${MANI:+"$MANI"} "$here" 2>&1); rc=$?
  [ $rc -eq 0 ] && ok "real module: check is green" || { echo "$out" | tail -n 8; no "real module: check is green"; }
fi

# ONE control copy, placed like every mutated copy (a sibling directory), checked green once;
# each case then copies the control and changes ONE file.
mkdir -p "$tmp/ctl"; [ -n "$CNT" ] || cp -R "$here/." "$tmp/ctl/"
if reg_ "control copy (same placement as the mutants): green"; then
  out=$(bash "$check" ${MANI:+"$MANI"} "$tmp/ctl" 2>&1) && ok "control copy (same placement as the mutants): green" || { echo "$out" | tail -n 5; no "control copy not green"; }
fi

# case <name> <relative file> <sed -e script | @append:<text> | @touch> <expected RED text>
case_() {
  local name=$1 file=$2 op=$3 want=$4 d f
  reg_ "$name" || return 0
  k=$((k+1)); d=$tmp/c$k; mkdir -p "$d"; cp -R "$tmp/ctl/." "$d/"
  f=$d/$file
  case $op in
    @touch) : > "$f";;
    @sub:*) # @sub:<old>=><new>: replace the first occurrence, literally (no regex, no sed dialect)
      c=$(<"$f"); o=${op#@sub:}; o=${o%%=>*}; nw=${op#*=>}; case $c in *"$o"*) c=${c%%"$o"*}$nw${c#*"$o"};; esac; printf '%s\n' "$c" > "$f"; cmp -s "$f" "$tmp/ctl/$file" && { no "$name: mutation changed nothing"; return; };;
    @append:*) printf '%s\n' "${op#@append:}" >> "$f";;
    *) cp "$f" "$f.orig"; sed -e "$op" "$f.orig" > "$f"; cmp -s "$f" "$f.orig" && { no "$name: mutation changed nothing"; return; }; rm -f "$f.orig";;
  esac
  out=$(bash "$check" ${MANI:+"$MANI"} "$d" 2>&1); rc=$?
  if [ $rc -ne 0 ] && [[ $out == *"$want"* ]]; then ok "$name RED ($want)"
  else no "$name: rc=$rc, wanted '$want', got: $(echo "$out" | head -n 3 | tr '\n' '|')"; fi
  [ $rc -ne 0 ] && [[ $out == *"$want"* ]] && echo "MUTATION-RED: $name"
}

first_alert=$(sed -n 's/^[[:space:]]*-[[:space:]]*alert:[[:space:]]*\([A-Za-z0-9_]*\).*/\1/p' "$here/nats/observability/alerts/nats.rules.yml" | head -n1)
seed="SU$(printf 'A%.0s' $(seq 1 54))"

case_ pins-latest           nats/image.lock 's/^server.tag = .*/server.tag = latest/' 'RED pins'
case_ pins-no-digest        nats/image.lock 's/^exporter.digest = .*/exporter.digest = sha256:abc/' 'RED pins: exporter'
case_ pins-too-young        nats/image.lock 's/^server.release_utc = .*/server.release_utc = 2026-11-30/' 'RED pins: server release is'
case_ compose-tag-drift     nats/compose.yml 's/2\.15\.3-alpine@/2.15.2-alpine@/g' 'RED compose-lock'
case_ hardening-root        nats/compose.yml '/user: "\${NATS_UID/d' 'RED hardening'
case_ hardening-caps        nats/compose.yml 's/cap_drop: \[ALL\]/cap_drop: []/' 'RED hardening'
case_ hardening-rw-rootfs   nats/compose.yml 's/read_only: true/read_only: false/' 'RED hardening'
case_ exporter-own-netns    nats/compose.observability.yml '/network_mode:/d' 'RED hardening'
case_ port-all-interfaces   nats/compose.yml 's/"127\.0\.0\.1:\${NATS_HOST_PORT:-4222}:4222"/"4222:4222"/' 'RED exposure'
case_ durability-lazy-fsync nats/conf/server.conf 's/sync_interval: always/sync_interval: 2m/' 'RED durability'
case_ monitoring-public     nats/conf/server.conf 's/http: 127.0.0.1:8222/http: 0.0.0.0:8222/' 'RED exposure'
case_ anonymous-user        nats/conf/server.conf '@append:no_auth_user: app' 'RED auth'
case_ no-system-account     nats/conf/server.conf '/^system_account:/d' 'RED auth'
case_ no-payload-limit      nats/conf/server.conf '/^max_payload:/d' 'RED limits'
case_ stray-secret-file     nats/secrets/app_password '@touch' 'RED secrets: unexpected file'
case_ nkey-seed-in-tree     nats/conf/server.conf "@append:# $seed" 'RED secrets: private key or NKey seed'
# auth.json is the source; auth.example.conf is generated and compared byte for byte
AJ=nats/auth.json
HASH='$2a$11$IXXh9EPvFFOQbBvjSsXgy.nREu4G3OKf6ebx/FOfN4BhudYnLTABi'
case_ auth-js-wildcard-publish   $AJ '@sub:"orders.>"=>"$JS.API.>"' 'is not allowed'
case_ auth-bare-wildcard-publish $AJ '@sub:"orders.>"=>">"' 'is not allowed'
case_ auth-single-quote-js       $AJ "@sub:\"orders.>\"=>\"'\$JS.API.>'\"" 'is not allowed'
case_ auth-hash-differential     $AJ '@sub:"orders.>"=>"orders.created#", "$JS.API.>"' 'is not allowed'
case_ auth-foreign-subject       $AJ '@sub:"orders.>"=>"billing.>"' 'is not allowed'
case_ auth-unknown-consumer      $AJ '@sub:"orders-worker"]=>"rogue"]' 'unknown consumer'
case_ auth-no-publish-list       $AJ '@sub:"publish": ["orders.>"], =>' 'has no publish list'
case_ auth-extra-user-no-perms   $AJ '@sub:{"user": "admin"=>{"user": "worker", "password": "'"$HASH"'"}, {"user": "admin"' 'user worker has no publish list'
case_ auth-no-admin-user         $AJ '@sub:"user": "admin"=>"user": "root"' 'no admin user'
case_ auth-plaintext-password    $AJ '@sub:"password": "'"$HASH"'", "publish"=>"password": "hunter2", "publish"' 'not a bcrypt hash'
case_ auth-duplicate-key         $AJ '@sub:"jetstream": true=>"jetstream": true, "jetstream": false' 'duplicate key'
case_ auth-unknown-key           $AJ '@sub:"jetstream": true=>"jetstream": true, "exports": []' 'unknown key'
case_ auth-conf-hand-edit-bytes  nats/secrets/auth.example.conf '@sub:jetstream: enabled=>jetstream:  enabled' 'not byte-identical'
case_ auth-conf-hand-edit-perm   nats/secrets/auth.example.conf '@sub:"_INBOX.>"=>">"' 'not byte-identical'
CR=$'\r'
case_ conf-max-connections-zero nats/conf/server.conf '@sub:max_connections: 1000=>max_connections: 0' 'is not the canonical line'
case_ conf-max-payload-zero     nats/conf/server.conf '@sub:max_payload: 1MB=>max_payload: 0MB' 'is not the canonical line'
case_ conf-file-store-zero      nats/conf/server.conf '@sub:max_file_store: 2GB=>max_file_store: 0GB' 'is not the canonical line'
case_ conf-cr-in-comment        nats/conf/server.conf "@sub:# nats/conf/server.conf=>#${CR} nats/conf/server.conf" 'carriage return'
case_ make-up-no-freshness      nats/Makefile '@sub:nats-gen-conf.py fresh=>true' 'RED make'
case_ cred-env-live            scripts/nats-live.sh '@append:docker run --rm -e NATS_PASSWORD=x img nats rtt' 'RED secrets: a credential in an environment or on an argv'
case_ cred-dockerenv-secret    scripts/nats-live.sh '@append:docker exec -e ADMIN_SECRET=x c true' 'RED secrets: a credential in an environment or on an argv'
case_ cred-argv-doc            nats/README.md '@append:nats pub orders.created x --password hunter2' 'RED secrets: a credential in an environment or on an argv'
case_ cred-token-bootstrap     nats/bootstrap/apply-streams.sh '@append:export NATS_TOKEN=abc' 'RED secrets: a credential in an environment or on an argv'
case_ secrets-world-readable    nats/bootstrap/gen-auth.sh 's/chmod 600 "\$out\/auth.conf"/chmod 644 "$out\/auth.conf"/' 'RED secrets'
case_ secrets-dir-755           nats/bootstrap/gen-auth.sh 's/chmod 700 "\$out"/chmod 755 "$out"/' 'RED secrets'
case_ secrets-no-umask          nats/bootstrap/gen-auth.sh 's/^umask 077/umask 022/' 'RED secrets'
case_ server-uid-hardcoded      nats/compose.yml '@sub:user: "${NATS_UID:-10001}:${NATS_GID:-10001}"=>user: "10001:10001"' 'RED hardening'
case_ conf-semicolon-smuggle     nats/conf/server.conf '@sub:max_payload: 1MB=>max_payload: 1MB; no_auth_user: admin' 'is not the canonical line'
case_ conf-comma-smuggle         nats/conf/server.conf '@sub:ping_max: 3=>ping_max: 3, no_auth_user: admin' 'is not the canonical line'
case_ conf-inline-comment        nats/conf/server.conf '@sub:ping_max: 3=>ping_max: 3 # x' 'is not the canonical line'
case_ conf-unknown-key           nats/conf/server.conf '@sub:ping_max: 3=>ping_max: 3
authorization { token: x }' 'is not the canonical line'
case_ conf-duplicate-http   nats/conf/server.conf '@append:http: 0.0.0.0:8222' "has key 'http' 2 times"
case_ conf-duplicate-jsblk  nats/conf/server.conf '@append:jetstream { sync_interval: "2m" }' 'exactly one jetstream block'
case_ consumer-ackwait-drift nats/consumers/ORDERS.orders-worker.json 's/"ack_wait": 5000000000/"ack_wait": 6000000000/' 'ack_wait must equal backoff[0]'
case_ stream-no-max-age     nats/streams/ORDERS.json '/"max_age"/d' 'RED streams'
case_ stream-no-max-bytes   nats/streams/ORDERS.json '/"max_bytes"/d' 'RED streams'
case_ stream-no-dedup-win   nats/streams/ORDERS.json '/"duplicate_window"/d' 'RED streams'
case_ stream-discard-unset  nats/streams/ORDERS.json '/"discard"/d' 'RED streams'
case_ stream-memory-storage nats/streams/ORDERS.json 's/"storage": "file"/"storage": "memory"/' 'RED streams'
case_ stream-two-replicas   nats/streams/ORDERS.json 's/"num_replicas": 1/"num_replicas": 2/' 'RED streams'
case_ consumer-infinite     nats/consumers/ORDERS.orders-worker.json 's/"max_deliver": 3/"max_deliver": -1/' 'RED consumers'
case_ consumer-no-ack       nats/consumers/ORDERS.orders-worker.json 's/"ack_policy": "explicit"/"ack_policy": "none"/' 'RED consumers'
case_ consumer-push         nats/consumers/ORDERS.orders-worker.json 's/"max_deliver": 3,/"max_deliver": 3, "deliver_subject": "x",/' 'RED consumers'
case_ consumer-unbounded    nats/consumers/ORDERS.orders-worker.json 's/"max_ack_pending": 1000/"max_ack_pending": -1/' 'RED consumers'
case_ dlq-wrong-subject     nats/streams/DLQ.json 's/MAX_DELIVERIES/TERMINATED/' 'RED dlq'
case_ readme-no-jepsen      nats/README.md 's/Jepsen/J/g' 'RED docs'
case_ readme-no-durability  nats/README.md 's/No JetStream stream = no durability/Streams are optional/' 'RED docs'
case_ metric-not-required   nats/observability/alerts/nats.rules.yml 's/gnatsd_healthz_status/gnatsd_bogus_metric/' 'RED metrics'
case_ alert-untested        nats/observability/alerts/nats.rules.test.yml "s/alertname: $first_alert/alertname: Other/" 'has no promtool test case'
case_ alert-no-runbook      nats/observability/RUNBOOK.md "s/^## $first_alert\$/## Other/" 'RED runbook'
case_ metrics-list-gutted   nats/observability/required-metrics.txt '2,$d' 'RED metrics'
case_ makefile-no-verify    nats/Makefile 's/^verify:/verifyx:/' 'RED make'

# freshness of a rendered auth.conf (make up): the render passes, a stale/hand-edited copy is refused
gen=$here/scripts/nats-gen-conf.py; ex=$tmp/ctl/nats/secrets/auth.example.conf
if reg_ "fresh: the generated conf is accepted"; then
  python3 -I "$gen" fresh "$tmp/ctl" "$ex" >/dev/null && ok "fresh: the generated conf is accepted" || no "fresh: generated conf refused"
fi
if reg_ "fresh: a stale/hand-edited conf is refused"; then
  sed 's/"_INBOX\.>"/">"/' "$ex" > "$tmp/stale.conf"
  python3 -I "$gen" fresh "$tmp/ctl" "$tmp/stale.conf" >/dev/null 2>&1 && no "fresh: stale conf accepted" || ok "fresh: a stale/hand-edited conf is refused"
fi

# the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as this run registered, and every selected
# case must have reported exactly once (a case that calls ok/no without reg_, or registers and never reports, turns this red)
if reg_ "selftest-count: the count hook equals this run, every case reported once"; then
  hook=$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')
  if [ "$hook" = "$N" ] && [ $((pass+fail+1)) = "$S" ]; then ok "selftest-count: the count hook equals this run, every case reported once"
  else no "selftest-count: hook says '$hook', this run registered $N; selected $S, reported $((pass+fail))"; fi
fi
[ -z "$CNT" ] || { echo "would run: $N ok"; exit 0; }
if [ -n "${SELFTEST_ONLY:-}" ] && [ "$S" = 0 ]; then echo "nats-selftest: SELFTEST_ONLY='$SELFTEST_ONLY' matched no case"; exit 1; fi

echo "nats-selftest: $pass ok, $fail failed, $((SECONDS-t0))s"
[ $fail -eq 0 ]
