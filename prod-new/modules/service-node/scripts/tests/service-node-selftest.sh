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

fresh
out="$("$check" "$work/u")"; rc=$?
if [ $rc -eq 0 ] && [ "$out" = "service-node-check: ok" ]; then ok "control: the template is green"; else bad "control: $out"; fi

mutant() { # name rule file sed-expression
  fresh; sub "$3" "$4"
  out="$("$check" "$work/u" || true)"
  if grep -q "^FAIL $2" <<<"$out"; then ok "$1 -> RED ($2)"; else bad "$1 stayed green: $out"; fi
}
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
fresh; printf 'export default {};\n' >"$work/u/.pnpmfile.mjs"; out="$("$check" "$work/u" || true)"
if grep -q '^FAIL pnpm-hooks' <<<"$out"; then ok ".pnpmfile.mjs present -> RED (pnpm-hooks)"; else bad ".pnpmfile.mjs stayed green"; fi
fresh; printf 'registry=https://example.invalid/\n' >"$work/u/.npmrc"; out="$("$check" "$work/u" || true)"
if grep -q '^FAIL pnpm-hooks' <<<"$out"; then ok ".npmrc present -> RED (pnpm-hooks)"; else bad ".npmrc stayed green"; fi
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
}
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
fresh; rm "$work/u/observability/alerts/node.rules.yml"
out="$("$check" "$work/u" || true)"
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'has no sibling rules file'* ]]; then ok "test file without its rules -> RED (alert-rules)"; else bad "test file without its rules stayed green: $out"; fi
fresh; printf 'x\n' >"$work/u/observability/alerts/extra.txt"
out="$("$check" "$work/u" || true)"
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'extra.txt is not'* ]]; then ok "stray file in observability/alerts -> RED (alert-rules)"; else bad "stray file in alerts stayed green: $out"; fi
fresh; printf 'x\n' >"$work/u/observability/notes.md"
out="$("$check" "$work/u" || true)"
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'notes.md is outside the allowlist'* ]]; then ok "stray file in observability -> RED (alert-rules)"; else bad "stray file in observability stayed green: $out"; fi

# alert-rules, second review round: an anchor must be the alert's OWN heading, `alert:` need not be the first key of its
# item, a missing alerts/ directory is RED, both fence styles, and two spellings promtool accepts stay GREEN
RULES='observability/alerts/node.rules.yml'; RTEST='observability/alerts/node.rules.test.yml'
amutant2() { # name file old1 new1 file2 old2 new2 why: two literal mutations, both asserted applied
  fresh
  if ! rsub "$2" "$3" "$4"; then bad "$1: the first mutation did not apply"; return; fi
  if ! rsub "$5" "$6" "$7"; then bad "$1: the second mutation did not apply"; return; fi
  out="$("$check" "$work/u" || true)"
  if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *"$8"* ]]; then ok "$1 -> RED (alert-rules)"; else bad "$1 stayed green or named another reason: $out"; fi
}
acontrol() { # name file old new: the literal mutation must apply and the check must STAY green
  fresh
  if ! rsub "$2" "$3" "$4"; then bad "$1: the mutation did not apply"; return; fi
  out="$("$check" "$work/u" || true)"
  if [ "$out" = "service-node-check: ok" ]; then ok "control: $1 stays green"; else bad "control: $1 went red: $out"; fi
}
amutant "runbook anchor of another alert" "$RULES" 'runbook: "RUNBOOK.md#svcmetricsabsent"' 'runbook: "RUNBOOK.md#svccommandsrejectedratiohigh"' 'SvcMetricsAbsent has no runbook annotation RUNBOOK.md#svcmetricsabsent'
amutant2 "alert key not first in its item, no runbook" "$RULES" $'- alert: SvcMetricsAbsent\n        expr: absent(svc_build_info)' $'- expr: absent(svc_build_info)\n        alert: SvcMetricsAbsent' "$RULES" 'runbook: "RUNBOOK.md#svcmetricsabsent"' 'note: x' 'SvcMetricsAbsent has no runbook annotation'
acontrol "alert key not first in its item" "$RULES" $'- alert: SvcMetricsAbsent\n        expr: absent(svc_build_info)' $'- expr: absent(svc_build_info)\n        alert: SvcMetricsAbsent'
amutant "heading only inside a ~~~ fence" observability/RUNBOOK.md '## SvcMetricsAbsent' $'~~~\n## SvcMetricsAbsent\n~~~' 'has no ## SvcMetricsAbsent heading'
fresh; rm -rf "$work/u/observability/alerts"
out="$("$check" "$work/u" || true)"
if [[ "$(grep '^FAIL alert-rules' <<<"$out")" == *'ships alert rules'* ]]; then ok "alerts directory deleted -> RED (alert-rules)"; else bad "alerts directory deleted stayed green: $out"; fi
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
}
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
fresh; rm -rf "$work/u/tests/contract"
if lanes; then bad "an empty lane stayed green"; else ok "empty lane -> RED (lanes-cover)"; fi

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
bash "$here/scripts/tests/lock-verify-selftest.sh" >"$work/lv.out" 2>&1 && ok "lock-verify selftest ($(tail -1 "$work/lv.out"))" || { bad "lock-verify selftest failed"; tail -20 "$work/lv.out"; }

# the wrapper removes only the container THIS run created: by id from --cidfile, never by name (a name may be someone else's), also after a
# timeout (`timeout` kills only the docker CLIENT). A fake `docker` on PATH records its calls and honours --cidfile: it writes an id only
# on a successful create and refuses to start when the file already exists; FAKE_CONFLICT=1 is a name conflict (rc 125, no cidfile).
fakebin="$work/fakebin"; mkdir -p "$fakebin"
cat >"$fakebin/docker" <<'FAKE'
#!/bin/sh
echo "$*" >>"$FAKE_DOCKER_LOG"
cid=""; prev=""
for a in "$@"; do [ "$prev" = --cidfile ] && cid="$a"; prev="$a"; done
if [ "$1" = run ]; then
  [ -z "${FAKE_CONFLICT:-}" ] || { echo "name conflict" >&2; exit 125; }
  if [ -n "$cid" ]; then [ ! -e "$cid" ] || exit 125; echo "id$$" >"$cid"; fi
  sleep "${FAKE_SLEEP:-30}"
fi
exit 0
FAKE
chmod +x "$fakebin/docker"
fakerun() { # <wrapper> <FAKE_CONFLICT> <FAKE_SLEEP> [env...]: runs it with a 1 s timeout against the fake, log in $work/docker.log
  : >"$work/docker.log"; local w="$1" c="$2" sl="$3"; shift 3
  env "$@" PATH="$fakebin:$PATH" FAKE_DOCKER_LOG="$work/docker.log" FAKE_CONFLICT="$c" FAKE_SLEEP="$sl" IN_NODE_TIMEOUT=1 "$w" true >/dev/null 2>&1
}
node_cases() { # <label> <wrapper>: the three behaviours; returns 0 when all hold
  local w="$2" ok=0
  fakerun "$w" 1 0 IN_NODE_NAME=someone-elses; grep -q '^rm ' "$work/docker.log" && { echo "$1: a name conflict removed something: $(grep '^rm ' "$work/docker.log")"; ok=1; }
  fakerun "$w" "" 30; grep -Eq '^rm -f id[0-9]+$' "$work/docker.log" && ! grep -Eq '^rm .*in-node-' "$work/docker.log" || { echo "$1: a timed-out run did not remove its own id (or removed by name)"; ok=1; }
  fakerun "$w" "" 0 IN_NODE_NAME=named; { grep -Eq '^rm -f id[0-9]+$' "$work/docker.log" && ! grep -Eq '^rm .*named' "$work/docker.log"; } || { echo "$1: a normal exit did not remove its id (or removed by name)"; ok=1; }
  return $ok
}
fresh
if o="$(node_cases in-node "$work/u/gates/in-node.sh")"; then ok "in-node.sh: a name conflict removes nothing; a timeout and a normal exit remove only its own id"; else bad "$o"; fi
fresh; sed -i.b 's/docker rm -f "$(cat "$cidd\/cid")"/docker rm -f "$name"/' "$work/u/gates/in-node.sh"
if cmp -s "$work/u/gates/in-node.sh" "$work/u/gates/in-node.sh.b"; then bad "in-node.sh by-name mutation did not apply"
elif node_cases in-node "$work/u/gates/in-node.sh" >/dev/null; then bad "in-node.sh removing by name stayed green"; else ok "in-node.sh: a trap that removes by name -> RED"; fi

echo "service-node-selftest: $pass ok, $fail failed"
[ "$fail" -eq 0 ]
