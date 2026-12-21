#!/usr/bin/env bash
# pulsar-selftest.sh - hermetic. Drives scripts/pulsar-check.sh over the REAL module files and over a mutated copy per
# rule. Each case: copy the tree, require the check GREEN on the unmutated copy (the control), apply ONE mutation, require
# the file actually changed, then require RED with the expected rule text. No docker, no network.
set -uo pipefail
shopt -u patsub_replacement 2>/dev/null || true   # bash 5.2: `&` in a ${x/pat/rep} replacement is literal, as in 3.2
here=$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)
check=$here/scripts/pulsar-check.sh
if [ -f "$here/module.json" ]; then MANI=--manifest; echo "manifest cases: run"; else MANI=""; echo "manifest cases: skipped (no module.json: assembled repository)"; fi
[ -z "${SELFTEST_ANNOUNCE_ONLY:-}" ] || exit 0   # the repo-side guard reads only the announcement above
tmp=$(mktemp -d "${TMPDIR:-/tmp}/pskl-pulsar-selftest.XXXXXX"); trap 'rm -rf "$tmp"' EXIT
pass=0; fail=0; k=0
t0=$SECONDS
# SELFTEST_ONLY=<regex> runs only the cases whose label matches and FAILS when it matches none. SELFTEST_COUNT_ONLY=1 prints
# `would run: N ok` (N = every case the full run reports, the filter ignored) and exits 0 before any case executes. Every
# case registers through reg_ and reports exactly once.
CNT=${SELFTEST_COUNT_ONLY:-}; N=0; S=0
sel() { [ -z "${SELFTEST_ONLY:-}" ] || [[ "$1" =~ $SELFTEST_ONLY ]]; }
reg_() { N=$((N+1)); [ -z "$CNT" ] || return 1; sel "$1" || return 1; S=$((S+1)); }
ok() { pass=$((pass+1)); echo "ok    $1"; }
no() { fail=$((fail+1)); echo "FAIL  $1"; }

if reg_ "real module: check is green"; then
  out=$(bash "$check" ${MANI:+"$MANI"} "$here" 2>&1); rc=$?
  if [ $rc -eq 0 ]; then ok "real module: check is green"; else echo "$out" | tail -n 8; no "real module: check is green"; fi
fi

# ONE control copy, placed like every mutated copy (a sibling directory), checked green once; each case copies the control
# and changes ONE file.
mkdir -p "$tmp/ctl"; [ -n "$CNT" ] || cp -R "$here/." "$tmp/ctl/"
if reg_ "control copy (same placement as the mutants): green"; then
  if out=$(bash "$check" ${MANI:+"$MANI"} "$tmp/ctl" 2>&1); then ok "control copy (same placement as the mutants): green"; else echo "$out" | tail -n 5; no "control copy (same placement as the mutants): green"; fi
fi

# sub1_ <text> <old> <new>: REPLY = text with the first literal old replaced (unchanged when old is empty or absent). bash 3.2's ${t/"old"/new} costs ~13 s on a 19 KB text under a UTF-8 locale; prefix/suffix cuts do not.
sub1_() { if [ -n "$2" ] && case $1 in *"$2"*) true;; *) false;; esac; then REPLY=${1%%"$2"*}$3${1#*"$2"}; else REPLY=$1; fi; }
# apply_ <dir> <file> <op>: @touch | @rm | @append:<text> | @sub:<old>=><new> | sed script. rc 1 = the mutation changed nothing.
apply_() {
  local d=$1 file=$2 op=$3 f c o nw
  f=$d/$file
  case $op in
    @touch) [ -e "$f" ] && return 1; mkdir -p "$(dirname "$f")"; : > "$f";;
    @rm) [ -e "$f" ] || return 1; rm -f "$f";;
    @sub:*) c=$(<"$f"); o=${op#@sub:}; o=${o%%=>*}; nw=${op#*=>}
      sub1_ "$c" "$o" "$nw"; printf '%s\n' "$REPLY" > "$f"
      cmp -s "$f" "$tmp/ctl/$file" && return 1;;
    @append:*) printf '%s\n' "${op#@append:}" >> "$f";;
    *) cp "$f" "$f.orig"; sed -e "$op" "$f.orig" > "$f"
       if cmp -s "$f" "$f.orig"; then rm -f "$f.orig"; return 1; fi
       rm -f "$f.orig";;
  esac
  return 0
}
# case_ <name> <relative file> <op> <expected RED text>
case_() {
  local name=$1 file=$2 op=$3 want=$4 d out rc
  reg_ "$name" || return 0
  k=$((k+1)); d=$tmp/c$k; mkdir -p "$d"; cp -R "$tmp/ctl/." "$d/"
  apply_ "$d" "$file" "$op" || { no "$name: mutation changed nothing (or the file was absent/present)"; return; }
  out=$(bash "$check" ${MANI:+"$MANI"} "$d" 2>&1); rc=$?
  if [ $rc -ne 0 ] && [[ $out == *"$want"* ]]; then ok "$name RED ($want)"
  else no "$name: rc=$rc, wanted '$want', got: $(echo "$out" | head -n 3 | tr '\n' '|')"; fi
  [ $rc -ne 0 ] && [[ $out == *"$want"* ]] && echo "MUTATION-RED: $name"
}

LK=pulsar/image.lock; CP=pulsar/compose.yml; CF=pulsar/conf/standalone.conf; NS=pulsar/namespaces/namespaces.json
RU=pulsar/observability/alerts/pulsar.rules.yml; RT=pulsar/observability/alerts/pulsar.rules.test.yml; RB=pulsar/observability/RUNBOOK.md
RD=pulsar/README.md; PR=pulsar/probe/DlqProbe.java; LV=scripts/pulsar-live.sh; IN=pulsar/bootstrap/init.sh; SC=pulsar/observability/prometheus-scrape.yml
jwt="eyJ$(printf 'a%.0s' {1..20}).$(printf 'b%.0s' {1..20}).$(printf 'c%.0s' {1..8})"   # built at run time: no secret-shaped literal in this file

# pins
case_ pins-latest          $LK 's/^pulsar.tag = .*/pulsar.tag = latest/' 'RED pins: pulsar: tag is latest'
case_ pins-no-digest       $LK 's/^pulsar.digest = .*/pulsar.digest = sha256:abc/' 'RED pins: pulsar: digest'
case_ pins-prom-digest     $LK 's/^prometheus.digest = .*/prometheus.digest = sha256:abc/' 'RED pins: prometheus: digest'
case_ pins-no-platform     $LK '/^pulsar.digest.linux\/amd64/d' 'per-platform digest linux/amd64'
case_ pins-stale           $LK 's/^verified_utc = .*/verified_utc = 2020-01-01/' 'RED pins-stale'
# compose
case_ compose-ref          $CP '@sub:sha256:34954c97=>sha256:00000000' 'RED compose-ref'
case_ compose-bind         $CP '@sub:"127.0.0.1:${PULSAR_HTTP_PORT:-8080}:8080"=>"${PULSAR_HTTP_PORT:-8080}:8080"' 'RED compose-bind'
case_ compose-readonly     $CP 's/read_only: true/read_only: false/' 'RED compose-hardening: read_only'
case_ compose-capdrop      $CP 's/cap_drop: \[ALL\]/cap_drop: []/' 'RED compose-hardening: cap_drop'
case_ compose-nnp          $CP 's/no-new-privileges:true/no-new-privileges:false/' 'RED compose-hardening: security_opt'
case_ compose-limits       $CP '/^    cpus: 2$/d;/^    mem_limit: /d' 'RED compose-hardening: no cpus'
case_ compose-health       $CP '@sub:Authorization=>Accept' 'RED compose-health: the healthcheck is not an authenticated call'
case_ compose-secret-env   $CP '@sub:PULSAR_LOG_DIR: /tmp/logs=>PULSAR_LOG_DIR: /tmp/logs
      PULSAR_ADMIN_TOKEN: x' 'RED compose-secrets: a token'
# conf
case_ conf-authn-off       $CF 's/^authenticationEnabled=true/authenticationEnabled=false/' 'RED conf-authn: authenticationEnabled'
case_ conf-provider        $CF 's/^authenticationProviders=.*/authenticationProviders=/' 'RED conf-authn: authenticationProviders'
case_ conf-authz-off       $CF 's/^authorizationEnabled=true/authorizationEnabled=false/' 'RED conf-authz'
case_ conf-anon            $CF '@append:anonymousUserRole=anonymous' 'RED conf-anon'
case_ conf-key-inline      $CF 's|^tokenSecretKey=.*|tokenSecretKey=data:;base64,AAAA|' 'RED conf-key'
case_ conf-metrics-open    $CF 's/^authenticateMetricsEndpoint=true/authenticateMetricsEndpoint=false/' 'RED conf-metrics-auth'
case_ conf-autocreate      $CF 's/^allowAutoTopicCreation=false/allowAutoTopicCreation=true/' 'RED conf-autocreate'
case_ conf-schema-update   $CF 's/^isAllowAutoUpdateSchemaEnabled=false/isAllowAutoUpdateSchemaEnabled=true/' 'RED conf-schema'
case_ conf-inactive        $CF 's/^brokerDeleteInactiveTopicsEnabled=false/brokerDeleteInactiveTopicsEnabled=true/' 'RED conf-inactive'
case_ conf-superuser-app   $CF 's/^superUserRoles=.*/superUserRoles=bootstrap-admin,broker-internal,orders-app/' 'RED conf-superusers'
case_ conf-broker-client   $CF 's|^brokerClientAuthenticationParameters=.*|brokerClientAuthenticationParameters=token:x|' 'RED conf-broker-client'
# namespace spec
case_ spec-tenant          $NS '@sub:"name": "shop"=>"name": "other"' 'RED spec-tenant'
case_ spec-retention       $NS '@sub:"time": "24h", =>' 'RED spec-retention: shop/orders'
case_ spec-backlog         $NS '@sub:"age_seconds": 86400=>"age_seconds": 0' 'RED spec-backlog: shop/orders'
case_ spec-backlog-policy  $NS '@sub:producer_exception=>drop_everything' 'RED spec-backlog-policy'
case_ spec-backlog-vs-ret  $NS '@sub:"size": "4G"=>"size": "1G"' 'RED spec-backlog-vs-retention'
case_ spec-ttl             $NS '@sub:"message_ttl_seconds": 604800=>"message_ttl_seconds": 0' 'RED spec-ttl'
case_ spec-schema          $NS '@sub:"auto_update": false=>"auto_update": true' 'RED spec-schema: shop/orders'
case_ spec-perms-action    $NS '@sub:["produce", "consume"]=>["produce", "consume", "functions"]' 'RED spec-perms'
case_ spec-superuser-app   $NS '@sub:"orders-app": [=>"bootstrap-admin": [' 'RED spec-superuser-app'
case_ spec-schema-file     $NS '@sub:"schema_file": "schemas/string.json"=>"schema_file": "schemas/nope.json"' 'RED spec-schema-file'
case_ spec-dlq-missing     $NS 's/"dead_letter"/"dead_letter_x"/' 'RED spec-dlq: shop/orders: role(s)'
case_ spec-dlq-topic       $NS '@sub:"dlq": "events-dlq"=>"dlq": "nope"' 'RED spec-dlq: shop/orders: dead_letter.dlq'
case_ spec-dlq-max         $NS '@sub:"max_redeliver_count": 3=>"max_redeliver_count": 0' 'RED spec-dlq: shop/orders: dead_letter.max_redeliver_count'
# consumer proof, secrets, tokens, scrape
case_ probe-nack           $PR 's/negativeAcknowledge/nackX/g' 'RED probe: DlqProbe.java no longer exercises negativeAcknowledge'
case_ probe-retry          $PR 's/reconsumeLater/laterX/g' 'RED probe: DlqProbe.java no longer exercises reconsumeLater'
case_ secrets-file         pulsar/secrets/pulsar_admin_token '@touch' 'RED secrets: pulsar/secrets/pulsar_admin_token'
case_ secrets-gitignore    pulsar/secrets/.gitignore 's/^\*$/x/' 'RED secrets: pulsar/secrets/.gitignore'
case_ secrets-jwt          $RD "@append:authParams=$jwt" 'RED secrets: pulsar/README.md carries a JWT-shaped literal'
case_ cred-argv-hc         pulsar/compose.yml 's|curl -sf -K - http|curl -sf -H Authorization:x http|' 'RED cred-argv'
case_ cred-argv-live       scripts/pulsar-live.sh '@append:curl -s -H "Authorization: Bearer $T" http://x' 'RED cred-argv'
case_ cred-argv-runbook    pulsar/observability/RUNBOOK.md '@append:curl -H "Authorization: Bearer abc" http://x/metrics/' 'RED cred-argv'
case_ cred-env-exec        scripts/pulsar-live.sh '@append:docker exec -e ADMIN_TOKEN=x c true' 'RED cred-argv'
case_ tokens-expiry        $IN 's/--expiry-time/--ttl/g' 'RED tokens-expiry'
case_ tokens-app-roles     $IN 's/app-roles/roles-app/g' 'RED tokens-roles'
case_ scrape-file          $SC 's/credentials_file/credentials/' 'RED scrape-auth'
case_ scrape-path          $SC 's|metrics_path: /metrics/|metrics_path: /metrics|' 'RED scrape-auth'
# alerts, tests, runbook
case_ alerts-severity      $RU 's/severity: page/severity: sev1/' 'RED alerts-severity'
case_ alerts-summary       $RU 's/summary:/sum:/' 'RED alerts-annotations'
case_ alerts-runbook-url   $RU 's|RUNBOOK.md#PulsarDown|RUNBOOK.md#Nope|' 'RED alerts-runbook: PulsarDown'
case_ alerts-runbook-sect  $RB 's/^## PulsarDeadLetters$/## Gone/' 'RED alerts-runbook: PulsarDeadLetters: no `## PulsarDeadLetters` section'
case_ alerts-no-test       $RT 's/PulsarDeadLetters/PulsarOther/g' 'RED alerts-tests: PulsarDeadLetters'
case_ alerts-no-quiet      $RT 's/exp_alerts: \[\]/exp_alerts: [{}]/g' 'RED alerts-tests: no quiet case'
case_ alerts-metric        $RU 's/pulsar_storage_size/pulsar_storage_sizex/' 'RED alerts-metrics'
case_ alerts-too-few       $RU '/alert: PulsarBacklogGrowing/,$d' 'RED alerts: 1 alert rules'
# makefile, readme, shell, live lane, manifest, files
case_ makefile-target      pulsar/Makefile 's/^verify:/verifyx:/' 'RED makefile: target verify missing'
case_ verify-live-prereq   pulsar/Makefile 's/^verify: check-fast test$/verify: check-fast test live/' 'RED verify-live: Makefile: verify runs the live lane'
case_ verify-live-recipe   pulsar/Makefile 's/^verify: check-fast test$/verify: check-fast test\n\tbash $(ROOT)\/scripts\/pulsar-live.sh/' 'RED verify-live: Makefile: verify runs the live lane'
case_ live-target-gone     pulsar/Makefile 's/^live:/livex:/' 'RED verify-live: Makefile: no `live` target'
case_ readme-nodo          $RD 's/^## What this does not do/## Limits/' 'RED readme'
case_ readme-schema        $RD 's/Schema registry/Registry/g' 'RED readme: README.md does not cover: Schema registry'
case_ shell-set-u          $LV 's/^set -uo pipefail/: nothing/' 'RED shell: scripts/pulsar-live.sh has no `set -u`'
case_ live-prune           $LV '@append:docker system prune -f' 'RED live-cleanup: pulsar-live.sh prunes'
case_ live-rm-by-id        $LV 's/docker rm -f -v "\$cid"/docker kill "$cid"/g' 'RED live-cleanup: pulsar-live.sh must remove its container'
case_ live-rm-by-name      $LV '@append:docker rm -f pspulsar-live-x' 'RED live-cleanup: pulsar-live.sh removes a container by name'
case_ live-coverage        $LV 's/DlqProbe\.java/Probe.java/g' 'RED live-coverage'
case_ files-runbook        $RB '@rm' 'RED files: pulsar/observability/RUNBOOK.md missing'
if [ -n "$MANI" ]; then
  case_ manifest-id        module.json 's/"id": "broker-pulsar"/"id": "broker-x"/' 'RED manifest: id'
  case_ manifest-placement module.json 's|"pulsar/\*\*": "root"|"pulsar/**": "other"|' 'RED manifest: placement'
fi

# meta: the harness itself. A no-op mutation is detected (not mistaken for a RED), and a benign edit leaves the gate green.
if reg_ "harness: a no-op mutation is refused, never counted as a RED"; then
  d=$tmp/noop; mkdir -p "$d"; cp -R "$tmp/ctl/." "$d/"
  if apply_ "$d" "$RD" '@sub:this text is not in the file at all=>x'; then no "harness: a no-op mutation is refused, never counted as a RED"; else ok "harness: a no-op mutation is refused, never counted as a RED"; fi
fi
if reg_ "harness: a benign edit stays green (the gate is not trigger-happy)"; then
  d=$tmp/benign; mkdir -p "$d"; cp -R "$tmp/ctl/." "$d/"; apply_ "$d" "$RD" '@append:A harmless extra sentence in the README.'
  if out=$(bash "$check" ${MANI:+"$MANI"} "$d" 2>&1); then ok "harness: a benign edit stays green (the gate is not trigger-happy)"; else echo "$out" | head -n 3; no "harness: a benign edit stays green (the gate is not trigger-happy)"; fi
fi
# SELFTEST_ONLY: a filter that matches nothing FAILS; one that matches runs only those cases. SELFTEST_COUNT_ONLY: the hook counts
# what this run registers, and every selected case reported once.
if reg_ "selftest-filter: a filter that matches nothing fails"; then
  out=$(SELFTEST_ONLY='^no-such-case-zz$' bash "${BASH_SOURCE[0]}" 2>&1); rc=$?
  if [ $rc -ne 0 ] && [[ $out == *"matched no case"* ]]; then ok "selftest-filter: a filter that matches nothing fails"; else no "selftest-filter: a filter that matches nothing fails"; fi
fi
if reg_ "selftest-filter: a filter that matches runs only those cases"; then
  out=$(SELFTEST_ONLY='^pins-latest$' bash "${BASH_SOURCE[0]}" 2>&1); rc=$?
  if [ $rc -eq 0 ] && [[ $out =~ pulsar-selftest:\ 1\ ok,\ 0\ failed ]]; then ok "selftest-filter: a filter that matches runs only those cases"; else no "selftest-filter: the matching filter ran something else: $(echo "$out" | tail -n 2 | tr '\n' '|')"; fi
fi
if reg_ "selftest-count: the count hook equals this run, every case reported once"; then
  hook=$(SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9][0-9]*\) ok$/\1/p')
  if [ "$hook" = "$N" ] && [ $((pass+fail+1)) = "$S" ]; then ok "selftest-count: the count hook equals this run, every case reported once"
  else no "selftest-count: hook says '$hook', this run registered $N; selected $S, reported $((pass+fail))"; fi
fi

[ -z "$CNT" ] || { echo "would run: $N ok"; exit 0; }
if [ -n "${SELFTEST_ONLY:-}" ] && [ "$S" = 0 ]; then echo "pulsar-selftest: SELFTEST_ONLY='$SELFTEST_ONLY' matched no case"; exit 1; fi
echo "pulsar-selftest: $pass ok, $fail failed, $((SECONDS-t0))s"
[ $fail -eq 0 ]
