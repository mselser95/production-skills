#!/usr/bin/env bash
# web-vue-selftest.sh: drives web-vue-check.sh against a hermetic fixture of the module and its sibling files (green control), then against
# one mutation per rule. Every mutation asserts that it APPLIED EXACTLY ONCE (a vacuous edit is a failure) and that the check goes RED with
# that rule's name; honest variants (a harmless edit) must stay GREEN. No node, no network, seconds.
#   SELFTEST_CHECK=PATH      run another copy of the check
#   SELFTEST_ONLY=REGEX      run only the cases whose label matches; fails when it matches none
#   SELFTEST_COUNT_ONLY=1    print `would run: N ok` (the number of cases a full run counts as ok) and stop; counted by the SAME case calls
# Final line: `<N> ok, <M> failed`. Exit 0 all ok, 1 a case failed, 2 cannot run.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD="$(cd "$HERE/../.." && pwd)"
MODS="$(cd "$MOD/.." && pwd)"
REPO="$(cd "$MODS/../.." && pwd)"
CHECK="${SELFTEST_CHECK:-$MOD/scripts/web-vue-check.sh}"
CNT="${SELFTEST_COUNT_ONLY:-}"
ONLY="${SELFTEST_ONLY:-}"
V=prod-new/modules/web-vue
A=$V/apps/web-vue
WR=prod-new/modules/web-react/apps/web
pass=0; failed=0; N=0; MATCHED=0
ok() { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); echo "FAIL $1${2:+ -- $2}"; }
if [ -z "$CNT" ]; then
  W="$(mktemp -d "${TMPDIR:-/tmp}/web-vue-selftest.XXXXXX")" || exit 2
  trap 'rm -rf -- "$W"' EXIT
  FIX="$W/fix"; mkdir -p "$FIX"
  # ONE pristine fixture: the module, the sibling files the check reads, the two cards. Every case copies it; nothing writes the live tree.
  ( cd "$REPO" && tar -c --exclude=node_modules --exclude=dist --exclude=.e2e-out --exclude=.e2e-report \
      "$V" \
      "$WR/e2e" "$WR/acceptance" "$WR/src" "$WR/test" "$WR/playwright.config.ts" "$WR/.env.example" "$WR/.gitignore" \
      prod-new/modules/design-system/packages/ui/package.json prod-new/modules/design-system/packages/ui/src/components/Button/Button.css \
      prod-new/modules/monorepo-root/pnpm-workspace.yaml prod-new/modules/monorepo-root/README.md prod-new/modules/monorepo-root/scripts/monorepo_check.py \
      prod-architect/cards/ui-rendering-model-choice.md prod-architect/cards/local-first-client-data.md ) | ( cd "$FIX" && tar -x ) || { echo "cannot build the fixture" >&2; exit 2; }
fi
[ -n "$CNT" ] || cat > "$W/edit.py" <<'PY'
import sys
path, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(path, encoding="utf-8").read()
if text.count(old) != 1:
    print("APPLIED %d" % text.count(old)); sys.exit(3)
open(path, "w", encoding="utf-8").write(text.replace(old, new, 1))
print("APPLIED 1")
PY
chk() { bash "$CHECK" "$1/$V" 2>&1; }
want() { # <label> -> 0 when this case should run (and registers it)
  N=$((N + 1))
  [ -z "$ONLY" ] || [[ $1 =~ $ONLY ]] || return 1
  MATCHED=$((MATCHED + 1))
  [ -z "$CNT" ] || { ok; return 1; }
  return 0
}
newcase() { C="$W/c$N"; cp -R "$FIX" "$C"; }
# red <rule> <label> <file under the fixture> <old> <new>: the edit applies exactly once and the check goes RED naming the rule
red() {
  want "$1 $2" || return 0
  newcase
  local out rc
  out="$(python3 -I -B "$W/edit.py" "$C/$3" "$4" "$5")" || { bad "$1 $2" "the mutation did not apply exactly once ($out)"; return 0; }
  out="$(chk "$C")"; rc=$?
  if [ "$rc" = 1 ] && grep -q "^FAIL $1: " <<<"$out"; then ok; else bad "$1 $2" "rc=$rc, no 'FAIL $1:' line: $(head -c 300 <<<"$out")"; fi
  if [ "$rc" = 1 ] && grep -q "^FAIL $1: " <<<"$out"; then echo "MUTATION-RED: $1 $2"; fi
}
# green <label> <file> <old> <new>: an honest edit (it applies once) leaves the check GREEN
green() {
  want "green $1" || return 0
  newcase
  local out rc
  out="$(python3 -I -B "$W/edit.py" "$C/$2" "$3" "$4")" || { bad "green $1" "the edit did not apply exactly once ($out)"; return 0; }
  out="$(chk "$C")"; rc=$?
  if [ "$rc" = 0 ]; then ok; else bad "green $1" "rc=$rc: $(head -c 300 <<<"$out")"; fi
}
# redfile <rule> <label> <shell command run in the copy>: for a mutation that is not a text edit (a file added or removed)
redfile() {
  want "$1 $2" || return 0
  newcase
  ( cd "$C" && eval "$3" ) >/dev/null 2>&1 || { bad "$1 $2" "the setup command failed"; return 0; }
  local out rc
  out="$(chk "$C")"; rc=$?
  if [ "$rc" = 1 ] && grep -q "^FAIL $1: " <<<"$out"; then ok; else bad "$1 $2" "rc=$rc: $(head -c 300 <<<"$out")"; fi
  if [ "$rc" = 1 ] && grep -q "^FAIL $1: " <<<"$out"; then echo "MUTATION-RED: $1 $2"; fi
}
PJ=$A/package.json

# ---- the control: the unmodified fixture is green
if want "control: the live module is green"; then
  out="$(chk "$FIX")"; rc=$?
  if [ "$rc" = 0 ] && grep -q '^web-vue-check: 23 rules, 0 findings$' <<<"$out"; then ok; else bad "control" "rc=$rc: $(head -c 300 <<<"$out")"; fi
fi
# ---- closed-world
redfile closed-world "a stray file" "echo x > $V/stray.txt"
redfile closed-world "a required file removed" "rm $A/src/locale.ts"
redfile closed-world "build output in the module" "mkdir -p $A/dist && echo x > $A/dist/x.js"
# ---- module.json
red module-json "requires loses web-react" $V/module.json '"requires": ["monorepo-root", "design-system", "web-react"]' '"requires": ["monorepo-root", "design-system"]'
red module-json "placement adds packages" $V/module.json '"apps/**": "root"' '"apps/**": "root", "packages/**": "root"'
red module-json "unit path moves" $V/module.json '"path": "apps/web-vue"' '"path": "apps/web"'
red module-json "scripts are no longer excluded" $V/module.json '"README.md",
    "scripts/**"' '"README.md"'
red module-json "the slot literal changes" $V/module.json '"literal": "ds-scope"' '"literal": "other-scope"'
# ---- manifest
red manifest "typecheck becomes tsc" $PJ '"typecheck": "vue-tsc -p tsconfig.json"' '"typecheck": "tsc -p tsconfig.json"'
red manifest "test loses the lint steps" $PJ '"test": "eslint . && eslint -c eslint.typed.config.js \"src/**/*.ts\" && vitest run"' '"test": "vitest run"'
red manifest "a postinstall script" $PJ '"dev": "vite",' '"dev": "vite", "postinstall": "node x.js",'
red manifest "a range instead of the catalog" $PJ '"vue": "catalog:"' '"vue": "^3.5.0"'
red manifest "typescript on the default catalog" $PJ '"typescript": "catalog:ts6"' '"typescript": "catalog:"'
red manifest "overrides in the manifest" $PJ '"engines":' '"overrides": {}, "engines":'
red deny-list "pinia" $PJ '"vue": "catalog:"' '"pinia": "catalog:", "vue": "catalog:"'
red deny-list "react" $PJ '"vue": "catalog:"' '"react": "catalog:", "vue": "catalog:"'
red deny-list "a router" $PJ '"vue": "catalog:"' '"vue-router": "catalog:", "vue": "catalog:"'
# ---- pins
red pins "README pin differs" $V/README.md 'vue 3.5.46
vue-eslint-parser' 'vue 3.5.45
vue-eslint-parser'
red pins "root catalog moves vue" prod-new/modules/monorepo-root/pnpm-workspace.yaml '  vue: 3.5.46' '  vue: 3.5.47'
red pins "root checker loses vue-tsc" prod-new/modules/monorepo-root/scripts/monorepo_check.py 'toks[0] in ("tsc", "vue-tsc")' 'toks[0] in ("tsc",)'
red pins "ts6 catalog is a range" prod-new/modules/monorepo-root/pnpm-workspace.yaml '    typescript: 6.0.3' '    typescript: ^6.0.3'
# ---- image-pin
red image-pin "tag latest" $A/e2e/runner-image 'v1.65.1-noble@' 'latest@'
red image-pin "web-react's image moves" $WR/e2e/runner-image 'sha256:1507' 'sha256:1508'
red image-pin "the version differs from the pinned runner" prod-new/modules/monorepo-root/pnpm-workspace.yaml '"@playwright/test": 1.65.1' '"@playwright/test": 1.65.2'
# ---- copy-sync
red copy-sync "the fixtures file drifts" $A/e2e/support/fixtures.ts 'throw new Error(`skips are not allowed' 'throw new Error(`skips ARE allowed'
red copy-sync "the config logic drifts" $A/src/config.ts "const LOCAL_ORIGINS = ['http://localhost', 'http://127.0.0.1'];" "const LOCAL_ORIGINS = ['http://localhost', 'http://127.0.0.1', 'http://example.test'];"
red copy-sync "the page flows drift" $A/e2e/flows.yaml 'id: F6' 'id: F7'
red copy-sync "a comment in a copied code file is a drift too (byte-equal, no comment stripping)" $A/src/config.ts '/** One request, from the first byte' '/** (a harmless extra comment) One request, from the first byte'
red copy-sync "an allowed origin hidden between a /* in a string and a */ in another" $A/src/config.ts "const LOCAL_ORIGINS = ['http://localhost', 'http://127.0.0.1'];" "const LOCAL_ORIGINS = ['http://localhost', 'http://127.0.0.1/*', 'http://evil.test', '*/'];"
red copy-sync "constants.ts drifts" $A/e2e/support/constants.ts 'export const APP_PORT = 4173;' 'export const APP_PORT = 4180;'
red copy-sync "the validator drifts from web-react's copy" $A/src/safeTarget.ts "const MAX_DECODES = 3;" "const MAX_DECODES = 4;"
red copy-sync "the wrapper drifts from web-react's copy" $A/src/navigation.ts "'noopener,noreferrer'" "'noopener'"
red copy-sync "the validator tests drift from web-react's copy" $A/test/safeTarget.test.ts "for (const ok of ['/', " "for (const ok of ['/x', "
# ---- ds-consumption
red ds-consumption "the css export is gone" prod-new/modules/design-system/packages/ui/package.json ',
    "./css/*": "./src/components/*/*.css"' ''
red ds-consumption "Button imports the React root" $A/src/ui/Button.vue "import '@ds-scope/ui/css/Button';" "import '@ds-scope/ui/css/Button';
import { Button as ReactButton } from '@ds-scope/ui';"
red ds-consumption "a style block" $A/src/screens/AccountSummary.vue '  </section>
</template>' '  </section>
</template>
<style>p { margin: 0; }</style>'
red ds-consumption "a raw colour in app.css" $A/src/app.css 'body {' 'body {
  border-color: #ff0000;'
red ds-consumption "the theme stylesheet is not imported" $A/src/main.ts "import '@ds-scope/theme/css';" ""
red ds-consumption "the Button stylesheet is not imported" $A/src/ui/Button.vue "import '@ds-scope/ui/css/Button';" ""
green "a comment in a Vue file" $A/src/ErrorNotice.vue 'const props' '// a harmless note
const props'
# ---- security
red no-v-html "v-html in a template" $A/src/App.vue '<h1>Account summary</h1>' '<h1 v-html="x" />'
red no-v-html "innerHTML in a module" $A/src/useRemote.ts 'const UNEXPECTED' 'document.body.innerHTML = "x"; const UNEXPECTED'
red no-v-html "document.write in a module" $A/src/ErrorNotice.vue 'const props' 'document.write("x"); const props'
red no-dynamic-code "eval" $A/src/useRemote.ts 'const UNEXPECTED' 'eval("1"); const UNEXPECTED'
red no-dynamic-code "new Function" $A/src/useRemote.ts 'const UNEXPECTED' 'const f = new Function("return 1"); const UNEXPECTED'
red lint-config "no-v-html off" $A/eslint.config.js "'vue/no-v-html': 'error'," "'vue/no-v-html': 'off',"
red lint-config "inline config allowed" $A/eslint.config.js 'noInlineConfig: true' 'noInlineConfig: false'
red lint-config "the essential preset is gone" $A/eslint.config.js "pluginVue.configs['flat/essential']," ""
red csp "script-src allows inline" $A/index.html "script-src 'self';" "script-src 'self' 'unsafe-inline';"
red csp "a second origin is named" $A/index.html "style-src 'self';" "style-src 'self' https://cdn.example.test;"
red csp "an inline script" $A/index.html '<title>' '<script>var a = 1;</script><title>'
red csp "a meta refresh in the page" $A/index.html '<title>' '<meta http-equiv="refresh" content="0;url=/">
    <title>'
red csp "no policy" $A/index.html 'http-equiv="Content-Security-Policy"' 'http-equiv="X-Other"'
red csp "connect-src loses the api origin" $A/index.html "connect-src 'self' __CSP_CONNECT_ORIGIN__;" "connect-src 'self';"
red bundle-exposure "envPrefix" $A/vite.config.ts 'build: { sourcemap: false },' "envPrefix: 'APP_', build: { sourcemap: false },"
red bundle-exposure "source maps on" $A/vite.config.ts 'sourcemap: false' 'sourcemap: true'
red bundle-exposure "a second variable" $A/.env.example 'VITE_API_BASE_URL=https' 'VITE_OTHER=1
VITE_API_BASE_URL=https'
red bundle-exposure "the whole environment object" $A/src/useRemote.ts 'const UNEXPECTED' 'const all = import.meta.env; const UNEXPECTED'
# ---- budget
red budget "a class with no budget" $A/scripts/budget.json '"css": 3000, ' ''
red budget "a zero budget" $A/scripts/budget.json '"js": 62000' '"js": 0'
red budget "the gate stops failing" $A/scripts/budget.ts 'process.exit(bad === 0 ? 0 : 1)' 'process.exit(0)'
red budget "the budget is off the CI path (e2e no longer ends with it)" $PJ ' && node scripts/budget.ts .e2e-out/main"' '"'
red budget "the build no longer runs the budget" $PJ 'vite build && node scripts/budget.ts dist' 'vite build'
red csp "the dev page keeps the policy (no dev plugin)" $A/vite.config.ts "apply: 'serve'" "apply: 'build'"
red lint-config "the object v-bind is no longer refused in app code" $A/eslint.config.js "...NO_DYNAMIC, NO_OBJECT_BIND, ...CAST_SYNTAX, NO_BRAND_NAME, NO_BRAND_QUERY]" "...NO_DYNAMIC, ...CAST_SYNTAX, NO_BRAND_NAME, NO_BRAND_QUERY]"
red lint-config "<component> is no longer refused" $A/eslint.config.js "VElement[name='component']" "VElement[name='componentx']"
red ds-consumption "Button lets the caller's aria win while loading" $A/src/ui/Button.vue 'defineOptions({ inheritAttrs: false });' ''
red guard "a rule the guard must keep is dropped (v-bind-object)" $A/test/support/rules.ts "  'v-bind-object': (f) =>" "  'v-bind-object-x': (f) =>"
# ---- navigation sinks
red navigation-sink "the validator stops refusing protocol-relative forms" $A/src/safeTarget.ts "form.startsWith('//')" "form.startsWith('///')"
red navigation-sink "the validator stops checking decoded control characters" $A/src/safeTarget.ts ': FORBIDDEN_DECODED).test(form)' ': FORBIDDEN).test(form)'
red navigation-sink "the validator accepts any https origin" $A/src/safeTarget.ts 'allowed.includes(url.origin)' 'true'
red navigation-sink "the validator drops the scheme allow-list on decoded forms" $A/src/safeTarget.ts "name !== 'https' && name !== 'mailto'" "name !== 'javascript' && name !== 'mailto'"
red navigation-sink "the validator tests are thinned (no encoded prefix case)" $A/test/safeTarget.test.ts '%2Fevil' '%2Fgood'
red navigation-sink "ESLint stops refusing the sink names" $A/eslint.config.js "...SINK_GLOBALS], 'no-restricted-syntax'" "], 'no-restricted-syntax'"
red navigation-sink "ESLint lets any file use the sinks (the wrapper-only ignore list changes)" $A/eslint.config.js "ignores: ['src/navigation.ts', 'src/wiring.ts', 'src/main.ts', 'src/safeTarget.ts', 'src/env.d.ts', 'src/shims.d.ts']" "ignores: ['src/wiring.ts', 'src/main.ts', 'src/safeTarget.ts', 'src/env.d.ts', 'src/shims.d.ts']"
red navigation-sink "the guard rule is dropped" $A/test/support/rules.ts "  'navigation-sink': (f) => {" "  'navigation-sink-x': (f) => {"
red navigation-sink "the binding rule is no longer anchored at the start" $A/test/support/rules.ts 'const CHECKED_BINDING = /^(?:linkTarget|appTarget)' 'const CHECKED_BINDING = /(?:linkTarget|appTarget)'
red navigation-sink "the brand is removed (a plain string would compile)" $A/src/safeTarget.ts 'export type SafeTarget = string & { readonly [BRAND]: true };' 'export type SafeTarget = string;'
red navigation-sink "the type proofs are gone" $A/test/safeTarget.types.test.ts 'export function typeProofs' 'export function proofsGone'
red navigation-sink "a wrapper takes a plain string" $A/src/navigation.ts 'export function navigate<T extends SafeTarget>(target: T & NotAny<T>,' 'export function navigate(target: string,'
red navigation-sink "a wrapper takes a plain SafeTarget again (an any would pass)" $A/src/navigation.ts 'export function navigate<T extends SafeTarget>(target: T & NotAny<T>,' 'export function navigate(target: SafeTarget,'
red navigation-sink "NotAny stops collapsing any" $A/src/navigation.ts 'type NotAny<T> = 0 extends 1 & T ? never : T;' 'type NotAny<T> = T;'
redfile navigation-sink "the wrapper file is deleted" "rm $A/src/navigation.ts"
red navigation-sink "canonical paths are no longer re-checked for //" $A/src/safeTarget.ts "canonical.startsWith('//')" "canonical.startsWith('///')"
red navigation-sink "mailto allows another parameter" $A/src/safeTarget.ts "['subject', 'body']" "['subject', 'body', 'cc']"
red guard "the navigation-wrapper fixture is dropped" $A/test/guard.test.ts "  'navigation-wrapper': { bad:" "  'navigation-wrapper-x': { bad:"
redfile navigation-sink "the validator tests are deleted" "rm $A/test/safeTarget.test.ts"
red guard "a navigation-sink fixture is dropped" $A/test/guard.test.ts "  'navigation-sink': { bad:" "  'navigation-sink-x': { bad:"
red navigation-sink "a second place mints the brand by a cast" $A/src/safeTarget.ts 'export function appTarget(' 'export const forged = (v: string): SafeTarget => v as SafeTarget;
export function appTarget('
red navigation-sink "the wrapper file may cast again (CAST_SYNTAX dropped there)" $A/eslint.config.js "{ files: ['src/navigation.ts'], rules: { 'no-restricted-syntax': ['error', ...CAST_SYNTAX] } }" "{ files: ['src/navigation.ts'], rules: { 'no-restricted-syntax': ['error'] } }"
red navigation-sink "the type-aware pass stops refusing any into a parameter" $A/eslint.typed.config.js "'@typescript-eslint/no-unsafe-argument': 'error'" "'@typescript-eslint/no-unsafe-argument': 'off'"
red navigation-sink "the type-aware pass loses its type information" $A/eslint.typed.config.js 'projectService: true' 'projectService: false'
red manifest "lint drops the type-aware pass" $PJ ' && eslint -c eslint.typed.config.js \"src/**/*.ts\""' '"'
red navigation-sink "assertions are allowed again (the TSAsExpression selector is dropped)" $A/eslint.config.js "TSAsExpression:not([typeAnnotation.typeName.name='const'])" "TSAsExpression[typeAnnotation.typeName.name='Nothing']"
red navigation-sink "overloads and declare are allowed again" $A/eslint.config.js "selector: 'TSDeclareFunction'" "selector: 'TSDeclareFunctionX'"
red navigation-sink "a .vue file may import the wrappers again" $A/eslint.config.js "group: ['**/navigation.ts']" "group: ['**/navigation-x.ts']"
red navigation-sink "the type-aware pass stops refusing an unsafe return" $A/eslint.typed.config.js "'@typescript-eslint/no-unsafe-return': 'error'" "'@typescript-eslint/no-unsafe-return': 'off'"
red navigation-sink "the type-aware pass stops refusing an unsafe call" $A/eslint.typed.config.js "'@typescript-eslint/no-unsafe-call': 'error'" "'@typescript-eslint/no-unsafe-call': 'off'"
red navigation-sink "the type-aware pass stops refusing unsafe member access" $A/eslint.typed.config.js "'@typescript-eslint/no-unsafe-member-access': 'error'" "'@typescript-eslint/no-unsafe-member-access': 'off'"
red navigation-sink "the type SafeTarget may be named everywhere again" $A/eslint.config.js "const NO_BRAND_NAME = {" "const NO_BRAND_NAME_GONE = {"
red navigation-sink "the type-query ban is dropped (typeof on the validators)" $A/eslint.config.js "const NO_BRAND_QUERY = {" "const NO_BRAND_QUERY_GONE = {"
red navigation-sink "ambient files become a glob again" $A/eslint.config.js "{ files: ['src/env.d.ts', 'src/shims.d.ts']" "{ files: ['src/**/*.d.ts']"
redfile navigation-sink "a script file under src" "echo 'export const a = 1;' > $A/src/extra.mjs"
redfile navigation-sink "a third ambient declaration file" "echo 'export {};' > $A/src/extra.d.ts"
red navigation-sink "the exact ambient list is dropped from the guard" $A/test/support/rules.ts "export const AMBIENT_FILES: readonly string[] = ['src/env.d.ts', 'src/shims.d.ts'];" "export const AMBIENT_FILES: readonly string[] = [];"
# ---- tests discipline
red provenance "a test without the header" $A/test/Button.test.ts '// provenance: candidate;' '// note: candidate;'
red no-skip "a skipped test" $A/test/Button.test.ts "it('type is passed through (submit)'" "it.skip('type is passed through (submit)'"
red no-skip "allowOnly true" $A/vitest.config.ts 'allowOnly: false' 'allowOnly: true'
red no-skip "retries allowed" $A/playwright.config.ts 'retries: 0' 'retries: 2'
red no-skip "passWithNoTests" $A/vitest.config.ts 'allowOnly: false,' 'allowOnly: false, passWithNoTests: true,'
red guard "a rule loses its fixture" $A/test/guard.test.ts "'no-skip': { bad:" "'no-skip-x': { bad:"
red guard "a rule is dropped" $A/test/support/rules.ts "  'url-binding': (f) => {" "  'url-binding-gone': (f) => {"
# ---- docs, defaults, cards
red docs "the Not proven section is gone" $V/README.md '## Not proven' '## Unproven'
red docs "the parity table is gone" $V/README.md '| Aspect | React `Button` | Vue `Button`' '| Aspect | A | B'
red default-react "the module README stops saying React is the default" $V/README.md '**The default frontend of a new repository is still React (`web-react`).**' '**web-vue is the default.**'
red default-react "monorepo-root README" prod-new/modules/monorepo-root/README.md 'React (`web-react`) remains the default frontend' 'Vue is the default frontend'
red default-react "the card" prod-architect/cards/ui-rendering-model-choice.md 'React stays the default' 'Vue is the default'
red cards "the rendering card loses web-vue" prod-architect/cards/ui-rendering-model-choice.md 'tools: web-react, web-vue, design-system' 'tools: web-react, design-system'
red cards "the local-first card loses web-vue" prod-architect/cards/local-first-client-data.md 'tools: web-react, web-vue, db-postgres' 'tools: web-react, db-postgres'
red docs "the unit README stops naming the app an alternative" $A/README.md 'this app is the alternative' 'this app is the one'
# ---- no schedule, tsconfig
redfile no-schedule "a workflow with a cron" "mkdir -p $V/.github/workflows && printf 'on:\n  schedule:\n    - cron: \"0 0 * * *\"\n' > $V/.github/workflows/x.yml"
red no-schedule "a trigger block in a unit file" $A/e2e/flows.yaml 'flows:' 'schedule:
  - cron: x
flows:'
red tsconfig "the strict base is not extended" $A/tsconfig.json '"extends": "../../tsconfig.base.json",' ''
red tsconfig "strict switched off" $A/tsconfig.json '"skipLibCheck": true' '"skipLibCheck": true, "strict": false'
red tsconfig "e2e tsconfig stops extending" $A/e2e/tsconfig.json '"extends": "../tsconfig.json"' '"extends": "../../tsconfig.json"'

# ---- the check refuses a missing module (rc 2), and the selftest's own filter and count
if want "usage: a directory with no module.json is refused with rc 2"; then
  if [ -d "$W" ]; then mkdir -p "$W/empty/prod-new/modules/web-vue"; bash "$CHECK" "$W/empty/prod-new/modules/web-vue" >/dev/null 2>&1; rc=$?; else rc=2; fi
  [ "$rc" = 2 ] && ok || bad "usage" "rc=$rc"
fi
# the count hook is this run: a nested COUNT_ONLY run (it executes no case) must report as many cases as this run counts as ok. The meta-case
# below is registered like every other (want), so the hook COUNTS it too: hook == run, with no "minus one".
if want "selftest-count: the count hook equals this run, every case reported once"; then
  hook="$(SELFTEST_COUNT_ONLY=1 SELFTEST_CHECK="$CHECK" bash "${BASH_SOURCE[0]}" | sed -n 's/^would run: \([0-9]*\) ok$/\1/p')"
  if [ "$hook" = "$((N))" ] && [ "$((pass + failed + 1))" = "$N" ]; then ok; else bad "selftest-count" "hook=$hook registered=$N reported=$((pass + failed + 1))"; fi
fi
if [ -n "$CNT" ]; then echo "would run: $pass ok"; exit 0; fi
if [ -n "$ONLY" ] && [ "$MATCHED" = 0 ]; then bad "SELFTEST_ONLY matches no case" "$ONLY"; fi
echo "$pass ok, $failed failed"
[ "$failed" = 0 ]
