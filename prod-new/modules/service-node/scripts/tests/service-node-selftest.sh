#!/usr/bin/env bash
# service-node-selftest.sh: drives service-node-check.sh against the real template (green control) and
# against one mutation per rule (each must go RED with that rule's name). Hermetic, seconds.
set -uo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
check="$here/scripts/service-node-check.sh"
work="$(mktemp -d)"; trap 'rm -rf "$work"' EXIT
pass=0; fail=0
ok() { pass=$((pass + 1)); echo "ok   $1"; }
bad() { fail=$((fail + 1)); echo "FAIL $1"; }

fresh() { rm -rf "$work/u"; mkdir "$work/u"; (cd "$here/template" && tar --exclude=node_modules -cf - .) | (cd "$work/u" && tar -xf -); }
sub() { sed -e "$2" "$work/u/$1" >"$work/u/.t" && mv "$work/u/.t" "$work/u/$1"; }

# ---- case pool. A case that only drives the checker against its OWN copy of the template (mutant, amutant, amutant2, acontrol,
# undecl_case) runs as a background job with its own scratch ($work/j<N>, so `fresh` and every $work/u in it are private); the
# parent replays each job's output IN CALL ORDER and adds its tally. Anything printed by the parent (ok/bad) first drains the pending
# jobs, so the output is line for line the serial run's. SELFTEST_JOBS=<n> sets the width (default nproc, at most 4; 1 = serial).
JN=0; JQ=(); JW="${SELFTEST_JOBS:-}"
if [[ ! "$JW" =~ ^[1-9][0-9]*$ ]]; then
  JW="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)"; [[ "$JW" =~ ^[1-9][0-9]*$ ]] || JW=2; [[ $JW -le 4 ]] || JW=4
fi
pool_drain() { local n a b
  for n in ${JQ[@]+"${JQ[@]}"}; do
    wait "${JP[n]}" 2>/dev/null; cat "$work/j$n.out"
    if read -r a b <"$work/j$n.res" 2>/dev/null && [[ "$a" =~ ^[0-9]+$ && "$b" =~ ^[0-9]+$ ]]; then pass=$((pass + a)); fail=$((fail + b))
    else fail=$((fail + 1)); echo "FAIL harness: the job for case $n ended without a result"; fi
    rm -rf "$work/j$n" "$work/j$n.out" "$work/j$n.res"
  done; JQ=(); }
JP=()
JR=()
pool_spawn() { local n=$((++JN)) fn="$1" top="$work"; shift
  while [[ ${#JR[@]} -ge $JW ]]; do wait "${JR[0]}" 2>/dev/null; JR=("${JR[@]:1}"); done   # a full pool waits for its oldest running job
  mkdir -p "$work/j$n"
  ( work="$top/j$n"; pass=0; fail=0; JQ=(); trap - EXIT; "$fn" "$@"; echo "$pass $fail" >"$top/j$n.res" ) >"$work/j$n.out" 2>&1 &
  JP[n]=$!; JQ+=("$n"); JR+=("$!"); }
pooled() { eval "$(declare -f "$1" | sed "1s/^$1 /__pooled_$1 /")"; eval "$1() { pool_spawn __pooled_$1 \"\$@\"; }"; }
ok() { pool_drain; pass=$((pass + 1)); echo "ok   $1"; }
bad() { pool_drain; fail=$((fail + 1)); echo "FAIL $1"; }

fresh
out="$("$check" "$work/u")"; rc=$?
if [ $rc -eq 0 ] && [ "$out" = "service-node-check: ok" ]; then ok "control: the template is green"; else bad "control: $out"; fi

mutant() { # name rule file sed-expression
  fresh; sub "$3" "$4"
  out="$("$check" "$work/u" || true)"
  if grep -q "^FAIL $2" <<<"$out"; then ok "$1 -> RED ($2)"; else bad "$1 stayed green: $out"; fi
  if grep -q "^FAIL $2" <<<"$out"; then echo "MUTATION-RED: $1 -> RED ($2)"; fi
}
pooled mutant
mutant "caret range"            exact-pins      package.json '/"zod"/s/4\.6\.7/^4.6.7/'
mutant "latest tag"             exact-pins      package.json '/"pino"/s/10\.4\.0/latest/'
mutant "floating image"         image-digest    image.lock   's/@sha256:[0-9a-f]*//'
mutant "release age 0"          release-age     pnpm-workspace.yaml 's/^minimumReleaseAge: 10080/minimumReleaseAge: 0/'
mutant "peer deps loose"        strict-peers    pnpm-workspace.yaml 's/^strictPeerDependencies: true/strictPeerDependencies: false/'
mutant "install scripts on"     install-scripts pnpm-workspace.yaml 's/^onlyBuiltDependencies: \[\]/onlyBuiltDependencies: [esbuild]/'
mutant "strict off"             tsconfig        tsconfig.json 's/"strict": true/"strict": false/'
mutant "erasable off"           tsconfig        tsconfig.json 's/"erasableSyntaxOnly": true/"erasableSyntaxOnly": false/'
mutant "lint preset dropped"    lint-preset     eslint.config.mjs 's/strictTypeChecked/recommended/g'
mutant "root container"         dockerfile      Dockerfile 's/^USER node$/USER root/'
mutant "second env reader"      env-one-place   src/platform/clock.ts 's/now(): Date {/now(): Date { void process.env["X"];/'
mutant "undocumented key"       config-keys     README.md 's/SVC_REVISION/SVC_REVISION, SVC_GHOST/'
mutant "bad metric name"        metric-names    observability/emitted-metrics.yaml 's/^- name: svc_build_info/- name: build_info/'
mutant "duplicate key overrides" release-age    pnpm-workspace.yaml '$a\
minimumReleaseAge: 0'
mutant "smuggled workspace key" workspace-keys  pnpm-workspace.yaml '$a\
minimumReleaseAgeExclude: [zod]'
mutant "overrides block"        exact-pins      package.json 's/"devDependencies": {/"overrides": {"zod": "1.0.0"},\
  "devDependencies": {/'
mutant "dependencies emptied"   exact-pins      package.json '/"zod": /d;/"pino": /d;/"vitest": /d;/"eslint": /d;/"prettier": /d;/"fast-check": /d'
# a schedule inserted into the workflow: the anchor occurs exactly once and exactly one `schedule:` key results (control: the green template above has none)
fresh; wfn=.github/workflows/node-unit.yml
if [ "$(grep -c '^  workflow_call:$' "$work/u/$wfn")" = 1 ] && [ "$(grep -c '^  schedule:$' "$work/u/$wfn")" = 0 ]; then
  sub "$wfn" '/^  workflow_call:$/i\
  schedule:\
    - cron: "1 2 * * *"'
  out="$("$check" "$work/u" || true)"
  if [ "$(grep -c '^  schedule:$' "$work/u/$wfn")" != 1 ]; then bad "a schedule trigger: the mutation did not apply exactly once"
  elif grep -q "^FAIL workflow-schedule" <<<"$out"; then ok "a schedule trigger in the workflow -> RED (workflow-schedule)"; else bad "a schedule trigger stayed green: $out"; fi
  if [ "$(grep -c '^  schedule:$' "$work/u/$wfn")" = 1 ] && grep -q "^FAIL workflow-schedule" <<<"$out"; then echo "MUTATION-RED: a schedule trigger in the workflow -> RED (workflow-schedule)"; fi
else bad "a schedule trigger: the anchor is not exactly once in the template workflow"; fi
fresh; sub "$wfn" '/^  workflow_call:$/a\
    cron: "1 2 * * *"'
out="$("$check" "$work/u" || true)"
if [ "$(grep -c '^    cron:' "$work/u/$wfn")" != 1 ]; then bad "a bare cron key: the mutation did not apply exactly once"
elif grep -q "^FAIL workflow-schedule" <<<"$out"; then ok "a bare cron key in the workflow -> RED (workflow-schedule)"; else bad "a bare cron key stayed green: $out"; fi
if [ "$(grep -c '^    cron:' "$work/u/$wfn")" = 1 ] && grep -q "^FAIL workflow-schedule" <<<"$out"; then echo "MUTATION-RED: a bare cron key in the workflow -> RED (workflow-schedule)"; fi
mutant "second FROM floating"   dockerfile      Dockerfile '$a\
FROM node:latest'
mutant "USER root last"         dockerfile      Dockerfile '$a\
USER root'
mutant "preset only in comment" lint-preset     eslint.config.mjs 's/^\(  *\)tseslint\.configs\.strictTypeChecked,/\1\/\/ tseslint.configs.strictTypeChecked,/'
mutant "install without lock"   dockerfile-lock Dockerfile 's/ --frozen-lockfile//'
mutant "install with dev deps"  dockerfile-lock Dockerfile 's/ --prod//'
mutant "pnpm version drift"     dockerfile-pnpm Dockerfile 's/pnpm@10\.34\.3/pnpm@10.0.0/'
mutant "pnpm@latest"            dockerfile-pnpm Dockerfile 's/pnpm@10\.34\.3/pnpm@latest/'
mutant "no-frozen later on line" dockerfile-lock Dockerfile 's/--frozen-lockfile --prod --ignore-scripts/--frozen-lockfile --prod --no-frozen-lockfile --ignore-scripts/'
mutant "frozen=false"           dockerfile-lock Dockerfile 's/--frozen-lockfile --prod/--frozen-lockfile=false --prod/'
mutant "--dev"                  dockerfile-lock Dockerfile 's/--prod --ignore-scripts/--dev --ignore-scripts/'
mutant "prod overridden later"  dockerfile-lock Dockerfile 's/--prod --ignore-scripts/--prod --ignore-scripts --prod=false/'
mutant "NODE_ENV development"   dockerfile-env  Dockerfile 's/^ENV NODE_ENV=production$/ENV NODE_ENV=development/'
mutant "NODE_ENV later override" dockerfile-env Dockerfile 's/^EXPOSE 8080$/EXPOSE 8080\nENV NODE_ENV=development/'
fresh; printf 'module.exports = {};\n' >"$work/u/.pnpmfile.cjs"; out="$("$check" "$work/u" || true)"
if grep -q '^FAIL pnpm-hooks' <<<"$out"; then ok ".pnpmfile.cjs present -> RED (pnpm-hooks)"; else bad ".pnpmfile.cjs stayed green"; fi
if grep -q '^FAIL pnpm-hooks' <<<"$out"; then echo "MUTATION-RED: .pnpmfile.cjs present -> RED (pnpm-hooks)"; fi
fresh; printf 'export default {};\n' >"$work/u/.pnpmfile.mjs"; out="$("$check" "$work/u" || true)"
if grep -q '^FAIL pnpm-hooks' <<<"$out"; then ok ".pnpmfile.mjs present -> RED (pnpm-hooks)"; else bad ".pnpmfile.mjs stayed green"; fi
if grep -q '^FAIL pnpm-hooks' <<<"$out"; then echo "MUTATION-RED: .pnpmfile.mjs present -> RED (pnpm-hooks)"; fi
fresh; printf 'registry=https://example.invalid/\n' >"$work/u/.npmrc"; out="$("$check" "$work/u" || true)"
if grep -q '^FAIL pnpm-hooks' <<<"$out"; then ok ".npmrc present -> RED (pnpm-hooks)"; else bad ".npmrc stayed green"; fi
if grep -q '^FAIL pnpm-hooks' <<<"$out"; then echo "MUTATION-RED: .npmrc present -> RED (pnpm-hooks)"; fi
mutant "unit.mk install keeps pnpmfile" install-flags unit.mk 's/ --ignore-pnpmfile//'
mutant "Dockerfile install keeps pnpmfile" install-flags Dockerfile 's/ --ignore-pnpmfile//'
mutant "Makefile install runs scripts" install-flags Makefile 's/ --ignore-scripts//'
mutant "payload in packageManager" pnpm-pin package.json 's/"packageManager": "pnpm@10.34.3"/"packageManager": "pnpm@10.34.3 >\/dev\/null; touch \/tmp\/x; true "/'
mutant "payload in image.lock"  image-digest    image.lock   's/^NODE_IMAGE=node:/NODE_IMAGE=x;touch$IFS\/tmp\/x;node:/'
mutant "gate sources image.lock" repo-data-sourced gates/audit.sh '$a\
. "$unit/image.lock"'
mutant "wrong node"             node-version    .nvmrc 's/26/22/'
fresh; printf '%s%s\n' '-----BEGIN RSA PRIVA' 'TE KEY-----' >"$work/u/src/key.txt"
out="$("$check" "$work/u" || true)"
if grep -q '^FAIL secrets' <<<"$out"; then ok "secret in tree -> RED (secrets)"; else bad "secret stayed green"; fi
if grep -q '^FAIL secrets' <<<"$out"; then echo "MUTATION-RED: secret in tree -> RED (secrets)"; fi

# alert-rules: literal replacements asserted APPLIED (a mutation that changed nothing is a failure, never a pass)
rsub() { # file old new: replace the first literal <old> in the unit copy; exit 1 when <old> is absent
  python3 -I -c 'import sys
p, o, n = sys.argv[1:4]
s = open(p, encoding="utf-8").read()
if o not in s: sys.exit(1)
open(p, "w", encoding="utf-8").write(s.replace(o, n, 1))' "$work/u/$1" "$2" "$3"
}
amutant() { # name file old new why: the literal mutation must apply and go RED with an alert-rules message containing <why>
  fresh
  if ! rsub "$2" "$3" "$4"; then bad "$1: the mutation did not apply"; return; fi
  out="$("$check" "$work/u" || true)"
  if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *"$5"* ]]; then ok "$1 -> RED (alert-rules)"; else bad "$1 stayed green or named another reason: $out"; fi
  if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *"$5"* ]]; then echo "MUTATION-RED: $1 -> RED (alert-rules)"; fi
}
pooled amutant
amutant "runbook heading removed"        observability/RUNBOOK.md '## SvcMetricsAbsent' '## Gone' 'has no ## SvcMetricsAbsent heading'
amutant "alert heading only in a code fence" observability/RUNBOOK.md '## SvcMetricsAbsent' $'```\n## SvcMetricsAbsent\n```' 'has no ## SvcMetricsAbsent heading'
amutant "lock digest truncated"          observability/image.lock 'sha256:9332054523223e2ddc18d8101799d54a4a8d823b030c53216f063a6c117773cd' 'sha256:9332' 'prometheus.digest is not sha256'
amutant "prometheus.tag=latest"          observability/image.lock 'prometheus.tag = v3.16.0' 'prometheus.tag=latest' 'must not be latest'
amutant "second prometheus.image line"   observability/image.lock 'prometheus.image = quay.io/prometheus/prometheus' $'prometheus.image = quay.io/prometheus/prometheus\nprometheus.image = other' 'exactly one prometheus.image'
amutant "runbook annotation dropped"     observability/alerts/node.rules.yml 'runbook: "RUNBOOK.md#svcmetricsabsent"' 'note: x' 'SvcMetricsAbsent has no runbook annotation'
amutant "severity dropped from labels"   observability/alerts/node.rules.yml 'labels: {severity: page}' 'labels: {team: x}' 'SvcMetricsAbsent has no severity'
amutant "severity only under annotations" observability/alerts/node.rules.yml $'labels: {severity: page}\n        annotations:' $'labels: {team: x}\n        annotations:\n          severity: page' 'SvcMetricsAbsent has no severity'
amutant "rule_files names another file"  observability/alerts/node.rules.test.yml '- node.rules.yml' '- other.rules.yml' 'rule_files must list exactly node.rules.yml'
amutant "alert with only a firing case"  observability/alerts/node.rules.test.yml $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: Other\n    exp_alerts: []' 'SvcMetricsAbsent has no quiet case'
amutant "alert with only a quiet case"   observability/alerts/node.rules.test.yml $'alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels:' $'alertname: Other\n    exp_alerts:\n    - exp_labels:' 'SvcMetricsAbsent has no firing case'
fresh; rm "$work/u/observability/alerts/node.rules.test.yml"
out="$("$check" "$work/u" || true)"
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'has no sibling node.rules.test.yml'* ]]; then ok "rules file without its test -> RED (alert-rules)"; else bad "rules file without its test stayed green: $out"; fi
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'has no sibling node.rules.test.yml'* ]]; then echo "MUTATION-RED: rules file without its test -> RED (alert-rules)"; fi
fresh; rm "$work/u/observability/alerts/node.rules.yml"
out="$("$check" "$work/u" || true)"
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'has no sibling rules file'* ]]; then ok "test file without its rules -> RED (alert-rules)"; else bad "test file without its rules stayed green: $out"; fi
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'has no sibling rules file'* ]]; then echo "MUTATION-RED: test file without its rules -> RED (alert-rules)"; fi
fresh; printf 'x\n' >"$work/u/observability/alerts/extra.txt"
out="$("$check" "$work/u" || true)"
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'extra.txt is not'* ]]; then ok "stray file in observability/alerts -> RED (alert-rules)"; else bad "stray file in alerts stayed green: $out"; fi
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'extra.txt is not'* ]]; then echo "MUTATION-RED: stray file in observability/alerts -> RED (alert-rules)"; fi
fresh; printf 'x\n' >"$work/u/observability/notes.md"
out="$("$check" "$work/u" || true)"
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'notes.md is outside the allowlist'* ]]; then ok "stray file in observability -> RED (alert-rules)"; else bad "stray file in observability stayed green: $out"; fi
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'notes.md is outside the allowlist'* ]]; then echo "MUTATION-RED: stray file in observability -> RED (alert-rules)"; fi

# alert-rules, second review round: an anchor must be the alert's OWN heading, `alert:` need not be the first key of its
# item, a missing alerts/ directory is RED, both fence styles, and two spellings promtool accepts stay GREEN
RULES='observability/alerts/node.rules.yml'; RTEST='observability/alerts/node.rules.test.yml'
amutant2() { # name file old1 new1 file2 old2 new2 why: two literal mutations, both asserted applied
  fresh
  if ! rsub "$2" "$3" "$4"; then bad "$1: the first mutation did not apply"; return; fi
  if ! rsub "$5" "$6" "$7"; then bad "$1: the second mutation did not apply"; return; fi
  out="$("$check" "$work/u" || true)"
  if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *"$8"* ]]; then ok "$1 -> RED (alert-rules)"; else bad "$1 stayed green or named another reason: $out"; fi
  if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *"$8"* ]]; then echo "MUTATION-RED: $1 -> RED (alert-rules)"; fi
}
pooled amutant2
acontrol() { # name file old new: the literal mutation must apply and the check must STAY green
  fresh
  if ! rsub "$2" "$3" "$4"; then bad "$1: the mutation did not apply"; return; fi
  out="$("$check" "$work/u" || true)"
  if [ "$out" = "service-node-check: ok" ]; then ok "control: $1 stays green"; else bad "control: $1 went red: $out"; fi
}
pooled acontrol
amutant "runbook anchor of another alert" "$RULES" 'runbook: "RUNBOOK.md#svcmetricsabsent"' 'runbook: "RUNBOOK.md#svccommandsrejectedratiohigh"' 'SvcMetricsAbsent has no runbook annotation RUNBOOK.md#svcmetricsabsent'
amutant2 "alert key not first in its item, no runbook" "$RULES" $'- alert: SvcMetricsAbsent\n        expr: absent(svc_build_info)' $'- expr: absent(svc_build_info)\n        alert: SvcMetricsAbsent' "$RULES" 'runbook: "RUNBOOK.md#svcmetricsabsent"' 'note: x' 'SvcMetricsAbsent has no runbook annotation'
acontrol "alert key not first in its item" "$RULES" $'- alert: SvcMetricsAbsent\n        expr: absent(svc_build_info)' $'- expr: absent(svc_build_info)\n        alert: SvcMetricsAbsent'
amutant "heading only inside a ~~~ fence" observability/RUNBOOK.md '## SvcMetricsAbsent' $'~~~\n## SvcMetricsAbsent\n~~~' 'has no ## SvcMetricsAbsent heading'
fresh; rm -rf "$work/u/observability/alerts"
out="$("$check" "$work/u" || true)"
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'ships alert rules'* ]]; then ok "alerts directory deleted -> RED (alert-rules)"; else bad "alerts directory deleted stayed green: $out"; fi
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'ships alert rules'* ]]; then echo "MUTATION-RED: alerts directory deleted -> RED (alert-rules)"; fi
acontrol "exp_alerts written before alertname" "$RTEST" $'- eval_time: 10m\n    alertname: SvcMetricsAbsent\n    exp_alerts: []' $'- eval_time: 10m\n    exp_alerts: []\n    alertname: SvcMetricsAbsent'
# fences follow CommonMark: closer = same char, at least as long, no info string; an opener's info string is allowed
amutant "heading inside a ~~~ fence with an info string" observability/RUNBOOK.md '## SvcMetricsAbsent' $'~~~text\n## SvcMetricsAbsent\n~~~' 'has no ## SvcMetricsAbsent heading'
amutant "heading inside a ~~~ fence holding a backtick-fence line" observability/RUNBOOK.md '## SvcMetricsAbsent' $'~~~\n```\n## SvcMetricsAbsent\n```\n~~~' 'has no ## SvcMetricsAbsent heading'
amutant "heading inside a backtick fence holding a ~~~ line" observability/RUNBOOK.md '## SvcMetricsAbsent' $'```\n~~~\n## SvcMetricsAbsent\n~~~\n```' 'has no ## SvcMetricsAbsent heading'
amutant "a shorter fence line does not close a longer fence" observability/RUNBOOK.md '## SvcMetricsAbsent' $'````\n```\n## SvcMetricsAbsent\n```\n````' 'has no ## SvcMetricsAbsent heading'
amutant "a closing fence with an info string does not close" observability/RUNBOOK.md '## SvcMetricsAbsent' $'```\n``` x\n## SvcMetricsAbsent\n```' 'has no ## SvcMetricsAbsent heading'
acontrol "heading after a closed ~~~ fence" observability/RUNBOOK.md '## SvcMetricsAbsent' $'~~~\ncode\n~~~\n## SvcMetricsAbsent'
acontrol "heading after a longer closing ~~~ fence" observability/RUNBOOK.md '## SvcMetricsAbsent' $'~~~\ncode\n~~~~~\n## SvcMetricsAbsent'
acontrol "heading after a four-backtick fence holding a shorter three-backtick line" observability/RUNBOOK.md '## SvcMetricsAbsent' $'````\n```\n````\n## SvcMetricsAbsent'
acontrol "a backtick line with a backtick in its info text is no fence" observability/RUNBOOK.md '## SvcMetricsAbsent' $'``` a`b\n## SvcMetricsAbsent'
# a test item without a usable exp_alerts (omitted, bare, null, ~): ONE finding naming the file and what to add, not a misleading
# "no quiet case". promtool itself reads all four as "no alerts"; the check wants the quiet case STATED.
undecl_case() { # name replacement-for-the-quiet-case's-exp_alerts-line
  fresh
  if ! rsub "$RTEST" $'alertname: SvcMetricsAbsent\n    exp_alerts: []' "$2"; then bad "$1: the mutation did not apply"; return; fi
  out="$("$check" "$work/u" || true)"; line="$(grep '^FAIL alert-rules' <<<"$out")"
  if [[ "$line" == *'node.rules.test.yml: the alert_rule_test for SvcMetricsAbsent has no exp_alerts: add `exp_alerts: []`'* && "$line" != *'; '* && "$line" != *'no quiet case'* && "$line" != *'no firing case'* ]]; then ok "$1 -> exactly one RED finding naming the file and the fix (alert-rules)"; else bad "$1 gave: $out"; fi
  if [[ "$line" == *'node.rules.test.yml: the alert_rule_test for SvcMetricsAbsent has no exp_alerts: add `exp_alerts: []`'* && "$line" != *'; '* && "$line" != *'no quiet case'* && "$line" != *'no firing case'* ]]; then echo "MUTATION-RED: $1 -> exactly one RED finding naming the file and the fix (alert-rules)"; fi
}
pooled undecl_case
undecl_case "a test item without exp_alerts" 'alertname: SvcMetricsAbsent'
undecl_case "a test item with a bare exp_alerts:" $'alertname: SvcMetricsAbsent\n    exp_alerts:'
undecl_case "a test item with exp_alerts: null" $'alertname: SvcMetricsAbsent\n    exp_alerts: null'
undecl_case "a test item with exp_alerts: ~" $'alertname: SvcMetricsAbsent\n    exp_alerts: ~'
# spellings of the quiet and the firing declaration that promtool accepts: spaces inside [], an inline comment, a comment before a block list
acontrol "a quiet case written [ ]" "$RTEST" $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: SvcMetricsAbsent\n    exp_alerts: [ ]'
acontrol "a quiet case with an inline comment" "$RTEST" $'alertname: SvcMetricsAbsent\n    exp_alerts: []' $'alertname: SvcMetricsAbsent\n    exp_alerts: []  # quiet'
acontrol "a firing case with a comment before its block list" "$RTEST" $'alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels:' $'alertname: SvcMetricsAbsent\n    exp_alerts:  # fires\n    - exp_labels:'
amutant "the only firing case becomes [ ]" "$RTEST" $'alertname: SvcMetricsAbsent\n    exp_alerts:\n    - exp_labels:' $'alertname: SvcMetricsAbsent\n    exp_alerts: [ ]\n  - eval_time: 10m\n    alertname: Other\n    exp_alerts:\n    - exp_labels:' 'SvcMetricsAbsent has no firing case'
acontrol "single-quoted runbook annotation" "$RULES" 'runbook: "RUNBOOK.md#svcmetricsabsent"' "runbook: 'RUNBOOK.md#svcmetricsabsent'"

lanes() { (cd "$work/u" && gates/lanes-cover.sh >/dev/null 2>&1); }
fresh; if lanes; then ok "control: every test is in a lane"; else bad "lanes control red"; fi
fresh; printf 'x\n' >"$work/u/tests/stray.test.ts"
if lanes; then bad "a stray test outside the lanes stayed green"; else ok "stray test outside the lanes -> RED (lanes-cover)"; fi
if ! lanes; then echo "MUTATION-RED: stray test outside the lanes"; fi
fresh; rm -rf "$work/u/tests/contract"
if lanes; then bad "an empty lane stayed green"; else ok "empty lane -> RED (lanes-cover)"; fi
if ! lanes; then echo "MUTATION-RED: empty lane"; fi

# in-node.sh: NODE_NATIVE is exactly unset, 0 or 1; the validation runs before any docker call
innode="$here/template/gates/in-node.sh"
for v in yes true 2 01 " 1"; do
  NODE_NATIVE="$v" IN_NODE_DRY=1 "$innode" true >/dev/null 2>&1; rc=$?
  if [ $rc -eq 2 ]; then ok "NODE_NATIVE='$v' -> exit 2"; else bad "NODE_NATIVE='$v' exited $rc"; fi
done
for v in 0 1; do
  NODE_NATIVE="$v" IN_NODE_DRY=1 "$innode" true >/dev/null 2>&1 && ok "control: NODE_NATIVE=$v accepted" || bad "NODE_NATIVE=$v refused"
done
(unset NODE_NATIVE; IN_NODE_DRY=1 "$innode" true >/dev/null 2>&1) && ok "control: NODE_NATIVE unset accepted" || bad "unset refused"
IN_NODE_WRITABLE=yes IN_NODE_DRY=1 "$innode" true >/dev/null 2>&1; [ $? -eq 2 ] && ok "IN_NODE_WRITABLE=yes -> exit 2" || bad "bad IN_NODE_WRITABLE accepted"
IN_NODE_WRITEBACK=src IN_NODE_DRY=1 "$innode" true >/dev/null 2>&1; [ $? -eq 2 ] && ok "IN_NODE_WRITEBACK without WRITABLE -> exit 2" || bad "writeback without writable accepted"
IN_NODE_WRITEBACK=src IN_NODE_WRITABLE=1 IN_NODE_DRY=1 "$innode" true >/dev/null 2>&1 && ok "control: WRITEBACK with WRITABLE=1 accepted" || bad "writable writeback refused"

# in-node.sh must refuse a hostile packageManager / image.lock BEFORE running anything (rc 2, nothing written)
inj() { # name file sed-expr extra-env
  fresh; sub "$2" "$3"; rm -f "$work/PWNED"
  env $4 IN_NODE_DRY=1 "$work/u/gates/in-node.sh" true >/dev/null 2>&1; rc=$?
  if [ $rc -eq 2 ] && [ ! -e "$work/PWNED" ]; then ok "$1 -> exit 2, nothing written"; else bad "$1: rc=$rc written=$([ -e "$work/PWNED" ] && echo yes || echo no)"; fi
  if [ $rc -eq 2 ] && [ ! -e "$work/PWNED" ]; then echo "MUTATION-RED: $1 -> exit 2, nothing written"; fi
}
for native in 0 1; do
  inj "packageManager payload (NODE_NATIVE=$native)" package.json "s#\"pnpm@10.34.3\"#\"pnpm@10.34.3 >/dev/null; echo pm > $work/PWNED; true \"#" "NODE_NATIVE=$native"
done
inj "packageManager with a bad sha suffix" package.json 's#"pnpm@10.34.3"#"pnpm@10.34.3+sha512.zz;id"#' "NODE_NATIVE=0"
inj "duplicate packageManager (first is valid, last is a payload)" package.json 's#^\( *\)"packageManager": "pnpm@10.34.3",#\1"packageManager": "pnpm@10.34.3",\n\1"packageManager": "pnpm@10.34.3 >/dev/null; echo > '"$work"'/PWNED; true ",#' "NODE_NATIVE=0"
inj "duplicate dependency key" package.json 's#^\( *\)"zod": "4.6.7"\(,*\)$#\1"zod": "4.6.7",\n\1"zod": "4.6.7"\2#' "NODE_NATIVE=0"
mutant "duplicate key in package.json" json-duplicate-keys package.json 's#^\( *\)"zod": "4.6.7"\(,*\)$#\1"zod": "4.6.7",\n\1"zod": "4.6.7"\2#'
inj "packageManager not semver" package.json 's#"pnpm@10.34.3"#"pnpm@latest"#' "NODE_NATIVE=0"
inj "image.lock payload" image.lock "s#^NODE_IMAGE=node:#NODE_IMAGE=x;echo > $work/PWNED;node:#" "NODE_NATIVE=0"
fresh; sub package.json 's#"pnpm@10.34.3"#"pnpm@10.34.3+sha512.0a1b2c"#'
IN_NODE_DRY=1 "$work/u/gates/in-node.sh" true >/dev/null 2>&1 && ok "control: a valid packageManager with a +sha512 suffix is accepted" || bad "valid suffix refused"
fresh; IN_NODE_DRY=1 "$work/u/gates/in-node.sh" true >/dev/null 2>&1 && ok "control: the real template is accepted" || bad "real template refused by in-node.sh"
cmp -s "$here/scripts/service-node-check.sh" "$here/template/gates/unit-check.sh" && ok "gates/unit-check.sh is a byte copy of service-node-check.sh" || bad "unit-check.sh drifted from service-node-check.sh"
cmp -s "$here/scripts/lock-verify.py" "$here/template/gates/lock-verify.py" && ok "gates/lock-verify.py is a byte copy of scripts/lock-verify.py" || bad "lock-verify.py drifted from the template copy"
cmp -s "$here/scripts/lock-verify.py" "$here/../monorepo-root/scripts/lock-verify.py" && ok "monorepo-root/scripts/lock-verify.py is a byte copy" || bad "lock-verify.py drifted from the monorepo-root copy"
fresh; dry="$(make -n -C "$work/u" -f Makefile lock-check IN=true 2>/dev/null)"; grep -q 'gates/lock-verify.py .*pnpm-lock.yaml .*pnpm-workspace.yaml' <<<"$dry" && ok "control: unit.mk lock-check runs lock-verify.py on the lock" || bad "unit.mk lock-check does not run lock-verify.py"
fresh; sed -i.b '/gates\/lock-verify.py/d' "$work/u/unit.mk"; dry="$(make -n -C "$work/u" -f Makefile lock-check IN=true 2>/dev/null)"; grep -q 'gates/lock-verify.py' <<<"$dry" && bad "mutant: lock-verify dropped from lock-check stayed detectable as present" || ok "mutant: dropping lock-verify from lock-check is visible to the wiring probe (RED)"
# p693 guard: the mutant Makefile must still parse and the lock-check recipe still be printed (make -n rc 0, non-empty, the lock-check recipe other than lock-verify intact); a make that crashes prints nothing too.
if ! { [ -n "$dry" ] && make -n -C "$work/u" -f Makefile lock-check IN=true >/dev/null 2>&1 && ! grep -q 'gates/lock-verify.py' "$work/u/unit.mk" && grep -q 'lock-check' "$work/u/unit.mk"; }; then
  bad "mutant: lock-verify dropped from lock-check -> the mutant Makefile does not parse or printed nothing (guard); not counted as caught"; echo "service-node-selftest: $pass ok, $fail failed"; exit 1
fi
grep -q 'gates/lock-verify.py' <<<"$dry" || echo "MUTATION-RED: lock-verify dropped from lock-check"
bash "$here/scripts/tests/lock-verify-selftest.sh" >"$work/lv.out" 2>&1 && ok "lock-verify selftest ($(tail -1 "$work/lv.out"))" || { bad "lock-verify selftest failed"; tail -20 "$work/lv.out"; }

# the wrapper removes only the container THIS run created: by id from --cidfile, never by name (a name may be someone else's), also after a
# timeout (`timeout` kills only the docker CLIENT); the cidfile is in a private directory that no container mounts (code in a container could
# otherwise write a foreign id there), and its content must be exactly one 64-hex id. A fake `docker` on PATH records its calls and honours
# --cidfile (an id only on a successful create; refuses an existing file); FAKE_CONFLICT=1 is a name conflict (rc 125, no cidfile);
# FAKE_FOREIGN=<id> makes the "container" write that id into every mounted path it can see; FAKE_CIDCONTENT=garbage|two corrupts the cidfile.
fakebin="$work/fakebin"; mkdir -p "$fakebin"
cat >"$fakebin/docker" <<'FAKE'
#!/bin/sh
echo "$*" >>"$FAKE_DOCKER_LOG"
cid=""; prev=""
for a in "$@"; do
  [ "$prev" = --cidfile ] && cid="$a"
  if [ "$prev" = -v ] && [ -n "${FAKE_FOREIGN:-}" ]; then
    src="${a%%:*}"   # the "container" writes a foreign id into every mounted path it can see
    if [ -d "$src" ]; then
      mkdir -p "$src/cid"
      for f in "$src/cid" "$src/sync.cid" "$src/run.cid"; do [ -d "$f" ] || echo "$FAKE_FOREIGN" >"$f"; done
      echo "$FAKE_FOREIGN" >"$src/cid/sync.cid"; echo "$FAKE_FOREIGN" >"$src/cid/run.cid"
      find "$src" -name '*cid*' -type f 2>/dev/null | while read -r f; do echo "$FAKE_FOREIGN" >"$f"; done
    fi
  fi
  prev="$a"
done
if [ "$1" = run ]; then
  [ -z "${FAKE_CONFLICT:-}" ] || { echo "name conflict" >&2; exit 125; }
  if [ -n "$cid" ]; then
    [ ! -e "$cid" ] || exit 125
    case "${FAKE_CIDCONTENT:-}" in
      garbage) echo "not-a-container-id" >"$cid" ;;
      two) printf '%s\n%s\n' "$(printf '%064x' 1)" "$(printf '%064x' 2)" >"$cid" ;;
      *) printf '%048x%016x\n' 0 "$$" >"$cid" ;;
    esac
  fi
  sleep "${FAKE_SLEEP:-30}"
fi
exit 0
FAKE
chmod +x "$fakebin/docker"
FOREIGN=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
fakerun() { # <wrapper> <env...>: runs it with a 1 s timeout against the fake, log in $work/docker.log
  : >"$work/docker.log"; local w="$1"; shift
  env "$@" PATH="$fakebin:$PATH" FAKE_DOCKER_LOG="$work/docker.log" IN_NODE_TIMEOUT=1 "$w" true >/dev/null 2>&1
}
node_cases() { # <label> <wrapper>: the behaviours; prints each broken one, returns 0 when all hold
  local w="$2" ok=0 id64='^rm -f [0-9a-f]{64}$'
  fakerun "$w" FAKE_CONFLICT=1 FAKE_SLEEP=0 IN_NODE_NAME=someone-elses; grep -q '^rm ' "$work/docker.log" && { echo "$1: a name conflict removed something: $(grep '^rm ' "$work/docker.log")"; ok=1; }
  fakerun "$w" FAKE_SLEEP=30; { grep -Eq "$id64" "$work/docker.log" && ! grep -Eq '^rm .*in-node-' "$work/docker.log"; } || { echo "$1: a timed-out run did not remove its own id (or removed by name)"; ok=1; }
  fakerun "$w" FAKE_SLEEP=0 IN_NODE_NAME=named; { grep -Eq "$id64" "$work/docker.log" && ! grep -Eq '^rm .*named' "$work/docker.log"; } || { echo "$1: a normal exit did not remove its id (or removed by name)"; ok=1; }
  fakerun "$w" FAKE_SLEEP=0 FAKE_FOREIGN="$FOREIGN"; if [[ "$(grep '^rm ' "$work/docker.log")" == *"$FOREIGN"* ]]; then echo "$1: removed a foreign id a container wrote into a mounted path"; ok=1; fi
  fakerun "$w" FAKE_SLEEP=0 FAKE_CIDCONTENT=garbage; grep -q '^rm ' "$work/docker.log" && { echo "$1: removed something on a garbage cidfile"; ok=1; }
  fakerun "$w" FAKE_SLEEP=0 FAKE_CIDCONTENT=two; grep -q '^rm ' "$work/docker.log" && { echo "$1: removed something on a two-line cidfile"; ok=1; }
  return $ok
}
# static rule on the wrapper text: no --cidfile path lies under a directory a -v mounts (the unit itself, or a scratch dir)
cidmount() { # <wrapper>: exit 1 and print the offender when a cidfile path is under a mounted source
  python3 -I -B - "$1" <<'PYX'
import re, sys
t = open(sys.argv[1], encoding="utf-8").read()
src = {m for m in re.findall(r'-v\s+"?\$\{?(\w+)', t)}
if "src_mount" in src:
    src |= {"unit"}
bad = [c for c in re.findall(r'--cidfile\s+"?\$\{?(\w+)', t) if c in src]
if "--cidfile" not in t:
    print("no --cidfile at all"); sys.exit(1)
if bad:
    print("cidfile under a mounted directory: " + ",".join(bad)); sys.exit(1)
PYX
}
fresh
if o="$(node_cases in-node "$work/u/gates/in-node.sh")"; then ok "in-node.sh: removes only its own id (conflict, timeout, normal exit, foreign id in a mounted path, garbage and two-line cidfiles)"; else bad "$o"; fi
fresh; sed -i.b 's/docker rm -f "$id"/docker rm -f "$name"/' "$work/u/gates/in-node.sh"
if cmp -s "$work/u/gates/in-node.sh" "$work/u/gates/in-node.sh.b"; then bad "in-node.sh by-name mutation did not apply"
elif node_cases in-node "$work/u/gates/in-node.sh" >/dev/null; then bad "in-node.sh removing by name stayed green"; else ok "in-node.sh: a trap that removes by name -> RED"; fi
fresh; sed -i.b 's/\[\[ \$id =~ \^\[0-9a-f\]{64}\$ \]\]/true/' "$work/u/gates/in-node.sh"
if cmp -s "$work/u/gates/in-node.sh" "$work/u/gates/in-node.sh.b"; then bad "in-node.sh no-validation mutation did not apply"
elif node_cases in-node "$work/u/gates/in-node.sh" >/dev/null; then bad "in-node.sh without the 64-hex check stayed green"; else ok "in-node.sh: no 64-hex check on the cidfile -> RED"; fi
fresh
for w in in-node audit; do
  if cidmount "$work/u/gates/$w.sh" >/dev/null; then ok "$w.sh: no --cidfile path under a mounted directory"; else bad "$w.sh: $(cidmount "$work/u/gates/$w.sh")"; fi
done
fresh; sed -i.b 's/--cidfile "$cidd\/cid"/--cidfile "$unit\/cid"/' "$work/u/gates/in-node.sh"
if cmp -s "$work/u/gates/in-node.sh" "$work/u/gates/in-node.sh.b"; then bad "in-node.sh cidfile-under-mount mutation did not apply"
elif cidmount "$work/u/gates/in-node.sh" >/dev/null; then bad "in-node.sh with the cidfile under the mounted unit stayed green"; else ok "in-node.sh: a cidfile under the mounted unit -> RED"; fi

SIGBASE="$work"

# ---- signals: a TERM or INT that reaches the wrapper while its docker client runs must reach the client at once and the container must be
# removed by id. The client runs as a BACKGROUND job the wrapper `wait`s for (a trap cannot run while a FOREGROUND child does: bash would hold
# the signal until the container finished, and a KILL above would orphan it). A fake `docker` on PATH records its calls and the signals it
# receives, hangs on the step FAKE_HANG names (all, the --network none gate step, or the pip/uv sync step), exits FAKE_EXIT on that step when set, ignores TERM when
# FAKE_IGNORE_TERM is set, and dies on `rm -f`; the wrapper is started with SIGINT at its default (a background job would ignore it) and
# only the wrapper is signalled.
SIGW="$SIGBASE/sig"; mkdir -p "$SIGW/bin" "$SIGW/tmp"
cat >"$SIGW/bin/docker" <<'FAKE'
#!/bin/sh
echo "$*" >>"$FAKE_DOCKER_LOG"
if [ "$1" = rm ]; then [ ! -s "$FAKE_PID" ] || kill -9 "$(cat "$FAKE_PID")" 2>/dev/null; exit 0; fi
[ "$1" = run ] || exit 0
cid=""; prev=""
for a in "$@"; do [ "$prev" = --cidfile ] && cid="$a"; prev="$a"; done
n=$(wc -l <"$FAKE_CREATED" 2>/dev/null || echo 0); n=$((n + 1))
id="$(printf '%048x%016x' "$n" "$$")"
[ -z "$cid" ] || { [ ! -e "$cid" ] || exit 125; echo "$id" >"$cid"; }
echo "$id" >>"$FAKE_CREATED"
case "$*" in *waivers.ts*) exit 0 ;; esac
case "$FAKE_HANG:$*" in
  all:*) ;;
  run:*"--network none"*) ;;
  sync:*"pip install"*) ;;
  *) exit 0 ;;
esac
[ -z "${FAKE_EXIT:-}" ] || exit "$FAKE_EXIT"
if [ -n "${FAKE_IGNORE_TERM:-}" ]; then trap 'echo TERM >>"$FAKE_SIGLOG"' TERM; else trap 'echo TERM >>"$FAKE_SIGLOG"; exit 143' TERM; fi
trap 'echo INT >>"$FAKE_SIGLOG"; exit 130' INT
echo $$ >"$FAKE_PID"
while :; do /bin/sleep 0.2; done
FAKE
chmod +x "$SIGW/bin/docker"
# sigrun <wrapper> <signal|none> <watchdog s> <FAKE_HANG all|run|sync> [env...]: start the wrapper, wait until the fake hangs (its pid file), signal ONLY the
# wrapper, wait for it up to the watchdog (then KILL it); sets sig_rc, sig_secs. Logs: $SIGW/log (docker calls), $SIGW/siglog, $SIGW/created
sigrun() {
  local w="$1" sig="$2" dog="${SIGDOG:-$3}" hang="$4" i=0 pid; shift 4
  : >"$SIGW/log"; : >"$SIGW/siglog"; : >"$SIGW/created"; rm -f "$SIGW/pid"
  env "$@" PATH="$SIGW/bin:$PATH" FAKE_DOCKER_LOG="$SIGW/log" FAKE_PID="$SIGW/pid" FAKE_SIGLOG="$SIGW/siglog" FAKE_CREATED="$SIGW/created" FAKE_HANG="$hang" \
    TMPDIR="$SIGW/tmp" python3 -I -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' "$w" sleep 60 >/dev/null 2>&1 &
  pid=$!
  while [ ! -s "$SIGW/pid" ] && [ "$i" -lt 100 ] && kill -0 "$pid" 2>/dev/null; do /bin/sleep 0.1; i=$((i + 1)); done
  sig_secs=0
  if [ "$sig" != none ]; then
    kill -s "${sig%%+*}" "$pid" 2>/dev/null
    if [[ $sig == *+* ]]; then /bin/sleep 0.5; kill -s "${sig#*+}" "$pid" 2>/dev/null; fi   # "TERM+INT": a second signal while the first is being handled
  fi
  i=0
  while kill -0 "$pid" 2>/dev/null && [ "$i" -lt $((dog * 10)) ]; do /bin/sleep 0.1; i=$((i + 1)); done
  sig_secs=$((i / 10)); sig_ds=$i   # tenths of a second from the LAST signal to the exit
  if kill -0 "$pid" 2>/dev/null; then kill -9 "$pid" 2>/dev/null; sig_rc=KILLED; wait "$pid" 2>/dev/null; else wait "$pid"; sig_rc=$?; fi
  [ ! -s "$SIGW/pid" ] || kill -9 "$(cat "$SIGW/pid")" 2>/dev/null
  return 0
}
# only ids this run created are removed, by id, and the hanging one is among them
sig_removed_ok() { # <hanging step id line number>
  local want rm_lines
  want="$(sed -n "${1}p" "$SIGW/created")"
  rm_lines="$(grep '^rm ' "$SIGW/log")"
  [ -n "$want" ] && [[ "$rm_lines" == *"rm -f $want"* ]] && [ -z "$(grep '^rm ' "$SIGW/log" | grep -Ev '^rm -f [0-9a-f]{64}$')" ]
}
# sig_suite <label> <wrapper> <FAKE_HANG all|run|sync> <line number of the hanging container in the created list> [env...]
sig_suite() {
  local label="$1" w="$2" hang="$3" ln="$4" out=""; shift 4
  sigrun "$w" TERM 5 "$hang" "$@"
  if [ "$sig_rc" = 143 ] && grep -q '^TERM$' "$SIGW/siglog" && sig_removed_ok "$ln"; then :; else out="$out TERM: rc=$sig_rc siglog=$(tr '\n' ',' <"$SIGW/siglog") rm=$(grep '^rm ' "$SIGW/log" | tr '\n' ',');"; fi
  sigrun "$w" INT 5 "$hang" "$@"
  if [ "$sig_rc" = 130 ] && grep -Eq '^(INT|TERM)$' "$SIGW/siglog" && sig_removed_ok "$ln"; then :; else out="$out INT: rc=$sig_rc siglog=$(tr '\n' ',' <"$SIGW/siglog");"; fi
  sigrun "$w" none 5 "$hang" FAKE_EXIT=7 "$@"
  if [ "$sig_rc" = 7 ]; then :; else out="$out exit code of a failing command: rc=$sig_rc (want 7);"; fi
  if [ -z "$out" ]; then return 0; fi
  echo "$label:$out"; return 1
}
sig_ignore() { # <label> <wrapper> <FAKE_HANG all|run|sync> <line>: a client that ignores TERM is bounded, then the container is removed by id
  sigrun "$2" TERM 20 "$3" FAKE_IGNORE_TERM=1
  if [ "$sig_rc" = 143 ] && [ "$sig_secs" -le 14 ] && sig_removed_ok "$4"; then return 0; fi
  echo "$1: a client that ignores TERM: rc=$sig_rc after ${sig_secs}s rm=$(grep '^rm ' "$SIGW/log" | tr '\n' ',')"; return 1
}
sig_second() { # <label> <wrapper> <FAKE_HANG all|run|sync> <line>: a SECOND signal while the first is being handled (the client ignores TERM, so the first only starts the bounded wait) ends the wrapper at once: 143, container removed by id
  local s out="" want
  for s in TERM+TERM INT+INT TERM+INT; do
    want=143; [[ $s == INT* ]] && want=130   # the code of the FIRST signal, as the jdk and elixir wrappers do
    sigrun "$2" "$s" 5 "$3" FAKE_IGNORE_TERM=1
    if [ "$sig_rc" = "$want" ] && [ "$sig_ds" -le 8 ] && sig_removed_ok "$4"; then :; else out="$out $s: rc=$sig_rc ${sig_ds}ds after the second signal (want $want within 8) rm=$(grep '^rm ' "$SIGW/log" | tr '\n' ',');"; break; fi
  done
  [ -z "$out" ] || { echo "$1:$out"; return 1; }
}

fresh
if o="$(sig_suite in-node "$work/u/gates/in-node.sh" all 1)"; then ok "in-node.sh: TERM and INT reach the client at once (143 / 130, removed by id), a failing command's exit code is kept"; else bad "$o"; fi
if o="$(sig_ignore in-node "$work/u/gates/in-node.sh" all 1)"; then ok "in-node.sh: a client that ignores TERM is bounded (143), then removed by id"; else bad "$o"; fi
if o="$(sig_second in-node "$work/u/gates/in-node.sh" all 1)"; then ok "in-node.sh: a second signal while the first is handled ends it at once with the first signal's code (143 after TERM, 130 after INT; removed by id)"; else bad "$o"; fi
if o="$(sig_second audit "$work/u/gates/audit.sh" all 2)"; then ok "audit.sh: a second signal while the first is handled ends it at once with the first signal's code (143 after TERM, 130 after INT; removed by id)"; else bad "$o"; fi
if o="$(sig_suite audit "$work/u/gates/audit.sh" all 2)"; then ok "audit.sh: TERM and INT reach the client at once (143 / 130, removed by id), a failing command's exit code is kept"; else bad "$o"; fi
fresh; sed -i.b '/kill -s TERM "\$child"/d' "$work/u/gates/in-node.sh"
if cmp -s "$work/u/gates/in-node.sh" "$work/u/gates/in-node.sh.b"; then bad "in-node.sh not-forwarded mutation did not apply"
elif SIGDOG=2 sig_suite in-node "$work/u/gates/in-node.sh" all 1 >/dev/null; then bad "in-node.sh with a signal that is not forwarded stayed green"; else ok "in-node.sh: a signal that is not forwarded to the client -> RED"; fi
fresh; sed -i.b 's/^run_fg timeout/timeout/' "$work/u/gates/in-node.sh"
if cmp -s "$work/u/gates/in-node.sh" "$work/u/gates/in-node.sh.b"; then bad "in-node.sh foreground mutation did not apply"
elif SIGDOG=2 sig_suite in-node "$work/u/gates/in-node.sh" all 1 >/dev/null; then bad "in-node.sh with the client in the foreground stayed green"; else ok "in-node.sh: the client back in the foreground -> RED"; fi
fresh; sed -i.b '/kill -s TERM "\$child"/d' "$work/u/gates/audit.sh"
if cmp -s "$work/u/gates/audit.sh" "$work/u/gates/audit.sh.b"; then bad "audit.sh not-forwarded mutation did not apply"
elif SIGDOG=2 sig_suite audit "$work/u/gates/audit.sh" all 2 >/dev/null; then bad "audit.sh with a signal that is not forwarded stayed green"; else ok "audit.sh: a signal that is not forwarded to the client -> RED"; fi
fresh; sed -i.b 's/^run_fg timeout/timeout/' "$work/u/gates/audit.sh"
if cmp -s "$work/u/gates/audit.sh" "$work/u/gates/audit.sh.b"; then bad "audit.sh foreground mutation did not apply"
elif SIGDOG=2 sig_suite audit "$work/u/gates/audit.sh" all 2 >/dev/null; then bad "audit.sh with the client in the foreground stayed green"; else ok "audit.sh: the client back in the foreground -> RED"; fi

for w in in-node audit; do
  case "$w" in in-node) ln=1 ;; *) ln=2 ;; esac
  fresh; sed -i.b "/^  trap \"exit \$1\" TERM INT/d" "$work/u/gates/$w.sh"
  if cmp -s "$work/u/gates/$w.sh" "$work/u/gates/$w.sh.b"; then bad "$w.sh no-second-signal mutation did not apply"
  elif SIGDOG=2 sig_second "$w" "$work/u/gates/$w.sh" all "$ln" >/dev/null; then bad "$w.sh without the second-signal exit stayed green"; else ok "$w.sh: no immediate exit on a second signal -> RED"; fi
done
pool_drain
echo "service-node-selftest: $pass ok, $fail failed"
[ "$fail" -eq 0 ]
