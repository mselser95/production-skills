#!/usr/bin/env bash
# mobile-react-native-selftest.sh: drives mobile-react-native-check.sh against a hermetic fixture of the module and its sibling files (green control), then
# against one mutation per rule. Every mutation asserts that it APPLIED EXACTLY ONCE (a vacuous edit is a failure) and that the check goes RED with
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
CHECK="${SELFTEST_CHECK:-$MOD/scripts/mobile-react-native-check.sh}"
CNT="${SELFTEST_COUNT_ONLY:-}"
ONLY="${SELFTEST_ONLY:-}"
V=prod-new/modules/mobile-react-native
A=$V/apps/mobile
WR=prod-new/modules/web-react/apps/web
pass=0; failed=0; N=0; MATCHED=0
ok() { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); echo "FAIL $1${2:+ -- $2}"; }
if [ -z "$CNT" ]; then
  W="$(mktemp -d "${TMPDIR:-/tmp}/mobile-react-native-selftest.XXXXXX")" || exit 2
  trap 'rm -rf -- "$W"' EXIT
  FIX="$W/fix"; mkdir -p "$FIX"
  # ONE pristine fixture: the module, the sibling files the check reads, the two cards. Every case copies it; nothing writes the live tree.
  ( cd "$REPO" && tar -c --exclude=node_modules --exclude=dist --exclude=.expo \
      "$V" \
      $WR/src/remote.ts $WR/src/openRemote.ts $WR/src/useRemote.ts $WR/src/source.ts $WR/src/locale.ts $WR/src/wiring.ts \
      prod-new/modules/design-system/packages/tokens/package.json \
      prod-new/modules/monorepo-root/pnpm-workspace.yaml prod-new/modules/monorepo-root/README.md \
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
CAT=prod-new/modules/monorepo-root/pnpm-workspace.yaml

# ---- the control: the unmodified fixture is green
if want "control: the live module is green"; then
  out="$(chk "$FIX")"; rc=$?
  if [ "$rc" = 0 ] && grep -q '^mobile-react-native-check: 27 rules, 0 findings$' <<<"$out"; then ok; else bad "control" "rc=$rc: $(head -c 300 <<<"$out")"; fi
fi

# ---- closed-world
redfile closed-world "a stray file" "echo x > $V/stray.txt"
redfile closed-world "a required file removed" "rm $A/src/shared/config.ts"
redfile closed-world "a native project in the module" "mkdir -p $A/android && echo x > $A/android/build.gradle"
redfile closed-world "a credential file" "echo x > $A/release.jks"
redfile closed-world "an .env file" "echo x > $A/.env"
# ---- module.json
red module-json "requires loses web-react" $V/module.json '"requires": ["monorepo-root", "design-system", "web-react"]' '"requires": ["monorepo-root", "design-system"]'
red module-json "placement adds packages" $V/module.json '"apps/**": "root"' '"apps/**": "root", "packages/**": "root"'
red module-json "unit path moves" $V/module.json '"path": "apps/mobile"' '"path": "apps/web"'
red module-json "scripts are no longer excluded" $V/module.json '"README.md",
    "scripts/**"' '"README.md"'
red module-json "the slot literal changes" $V/module.json '"literal": "ds-scope"' '"literal": "other-scope"'
# ---- manifest
red manifest "typecheck becomes a script chain" $PJ '"typecheck": "tsc -p tsconfig.json"' '"typecheck": "tsc -p tsconfig.json && echo ok"'
red manifest "test loses the bundle gate" $PJ ' && node scripts/bundle-check.ts"' '"'
red manifest "test loses the lint step" $PJ ' && eslint . && jest --ci' ' && jest --ci'
red manifest "an e2e script appears (the root would ask for a runner image)" $PJ '"start": "expo start",' '"start": "expo start", "e2e": "maestro test e2e/maestro",'
red manifest "a postinstall script" $PJ '"start": "expo start",' '"start": "expo start", "postinstall": "node x.js",'
red manifest "expo-system-ui is dropped (Android would ignore userInterfaceStyle)" $PJ '    "expo-system-ui": "catalog:",
' ''
red manifest "a range instead of the catalog" $PJ '"expo": "catalog:"' '"expo": "^58.0.0"'
red manifest "typescript on the default catalog" $PJ '"typescript": "catalog:ts6"' '"typescript": "catalog:"'
red manifest "react on the default catalog (19.3.1 against a renderer built for 19.3.0)" $PJ '"react": "catalog:rn"' '"react": "catalog:"'
red manifest "the rn catalog on another package" $PJ '"expo": "catalog:"' '"expo": "catalog:rn"'
red manifest "overrides in the manifest" $PJ '"engines":' '"overrides": {}, "engines":'
red manifest "a jest key in the manifest" $PJ '"engines":' '"jest": {}, "engines":'
red manifest "a package leaves the runtime list" $PJ '    "expo-secure-store": "catalog:",
' ''
red deny-list "AsyncStorage" $PJ '"expo": "catalog:",' '"@react-native-async-storage/async-storage": "catalog:", "expo": "catalog:",'
red deny-list "a WebView" $PJ '"expo": "catalog:",' '"react-native-webview": "catalog:", "expo": "catalog:",'
red deny-list "expo-updates" $PJ '"expo": "catalog:",' '"expo-updates": "catalog:", "expo": "catalog:",'
red deny-list "a navigation library" $PJ '"expo": "catalog:",' '"@react-navigation/native": "catalog:", "expo": "catalog:",'
red deny-list "an environment loader" $PJ '"expo": "catalog:",' '"react-native-dotenv": "catalog:", "expo": "catalog:",'
red deny-list "a second HTTP client" $PJ '"expo": "catalog:",' '"axios": "catalog:", "expo": "catalog:",'
# ---- pins
red pins "README pin differs" $V/README.md 'expo 58.1.0
expo-build-properties' 'expo 58.1.1
expo-build-properties'
red pins "root catalog moves expo" $CAT '  expo: 58.1.0' '  expo: 58.1.1'
red pins "the rn catalog is a range" $CAT '    react: 19.3.0' '    react: ^19.3.0'
red pins "the rn catalog's react-dom differs" $CAT '    react-dom: 19.3.0' '    react-dom: 19.3.1'
red pins "ts6 catalog is a range" $CAT '    typescript: 6.0.3' '    typescript: ^6.0.3'
# ---- copy-sync
red copy-sync "useRemote drifts" $A/src/shared/useRemote.ts 'const UNEXPECTED' 'const UNEXPECTED_X'
red copy-sync "wiring drifts" $A/src/shared/wiring.ts "credentials: 'omit'" "credentials: 'include'"
red copy-sync "remote drifts" $A/src/shared/remote.ts 'export const SLOT' 'export const SLOT_X'
red copy-sync "web-react's source moves" $WR/src/source.ts 'readonly getAccount' 'readonly getAccountX'
red copy-sync "a comment in a copied file is a drift too (byte-equal)" $A/src/shared/locale.ts 'The one display locale' '(a harmless extra comment) The one display locale'
# ---- ds-consumption
red ds-consumption "the json export is gone" prod-new/modules/design-system/packages/tokens/package.json '"./json": "./dist/tokens.json"' '"./json-x": "./dist/tokens.json"'
red ds-consumption "tokens.ts stops reading the export" $A/src/ui/tokens.ts "from '@ds-scope/tokens/json'" "from './local-tokens.json'"
red ds-consumption "the declaration of the export is gone" $A/src/ui/tokens-json.d.ts "declare module '@ds-scope/tokens/json'" "declare module '@ds-scope/tokens/other'"
red ds-consumption "a feature imports the React ui package" $A/src/features/account/ErrorNotice.tsx "import { View } from 'react-native';" "import { View } from 'react-native';
import { Button as WebButton } from '@ds-scope/ui';"
red ds-consumption "the css theme is imported" $A/src/App.tsx "import { SafeAreaProvider } from 'react-native-safe-area-context';" "import { SafeAreaProvider } from 'react-native-safe-area-context';
import '@ds-scope/theme/css';"
red ds-consumption "the rem base is not stated" $A/src/ui/tokens.ts 'const REM = 16;' 'const BASE = 16;'
# ---- design-tokens
red design-tokens "a raw colour in a feature" $A/src/features/account/ErrorNotice.tsx 'borderRadius: theme.radius.md,' "borderRadius: theme.radius.md, backgroundColor: '#ff0000',"
red design-tokens "an rgb colour in a feature" $A/src/features/account/ErrorNotice.tsx 'borderColor: theme.color.border.default,' "borderColor: 'rgb(0, 0, 0)',"
red design-tokens "a raw number in a style" $A/src/features/account/ErrorNotice.tsx 'padding: theme.space.inset.md,' 'padding: 24,'
red design-tokens "a raw number in a primitive" $A/src/ui/Button.tsx 'borderRadius: theme.radius.md,' 'borderRadius: 8,'
green "a raw number inside a comment and a string" $A/src/StartupError.tsx 'const TEXT:' "// padding: 24 is what it used to be
const NOTE = 'padding: 24';
const TEXT:"
# ---- button-contract
red button-contract "the caller's aria is no longer removed" $A/src/ui/Button.tsx "{...withoutOwned(rest)}" "{...rest}"
red button-contract "an owned key leaves the list" $A/src/ui/Button.tsx "const OWNED_KEYS = ['accessibilityState', 'aria-busy', 'aria-disabled', 'disabled', 'accessibilityRole', 'hitSlop'] as const;" "const OWNED_KEYS = ['accessibilityState', 'aria-busy', 'disabled', 'accessibilityRole', 'hitSlop'] as const;"
red button-contract "disabled={false} overrides the state again" $A/src/ui/Button.tsx 'disabled={disabled ? true : undefined}' 'disabled={disabled}'
red button-contract "a press while loading is not swallowed" $A/src/ui/Button.tsx 'if (!inert) onPress?.();' 'onPress?.();'
red button-contract "the touch target is not filled" $A/src/ui/Button.tsx 'hitSlop={touchSlop(theme, size)}' 'hitSlop={undefined}'
red button-contract "a variant is added" $A/src/ui/Button.tsx "['primary', 'secondary', 'destructive']" "['primary', 'secondary', 'destructive', 'ghost']"
# ---- expo-config
red expo-config "updates enabled" $A/app.json '"updates": { "enabled": false }' '"updates": { "enabled": true }'
red expo-config "a deep-link scheme" $A/app.json '"orientation": "portrait",' '"orientation": "portrait", "scheme": "account",'
red expo-config "a runtime version" $A/app.json '"orientation": "portrait",' '"orientation": "portrait", "runtimeVersion": "1.0.0",'
red expo-config "an extra block (public in the bundle)" $A/app.json '"orientation": "portrait",' '"orientation": "portrait", "extra": { "key": "v" },'
red expo-config "ATS switched off" $A/app.json '"NSAllowsArbitraryLoads": false' '"NSAllowsArbitraryLoads": true'
red expo-config "cleartext allowed in the plugin" $A/app.json '"usesCleartextTraffic": false' '"usesCleartextTraffic": true'
red expo-config "the cleartext plugin is gone" $A/app.json '"plugins": [["expo-build-properties", { "android": { "usesCleartextTraffic": false } }]]' '"plugins": []'
red expo-config "backup allowed" $A/app.json '"allowBackup": false' '"allowBackup": true'
red expo-config "an intent filter" $A/app.json '"allowBackup": false' '"allowBackup": false, "intentFilters": []'
red expo-config "bundle ids differ" $A/app.json '"bundleIdentifier": "com.example.accountmobile"' '"bundleIdentifier": "com.example.other"'
red expo-config "the system appearance is ignored" $A/app.json '"userInterfaceStyle": "automatic"' '"userInterfaceStyle": "light"'
# ---- bundle-exposure
red bundle-exposure "a second variable" $A/.env.example 'EXPO_PUBLIC_API_BASE_URL=https' 'EXPO_PUBLIC_OTHER=1
EXPO_PUBLIC_API_BASE_URL=https'
red bundle-exposure "the whole environment object" $A/index.ts 'const ACCOUNT_ID = 4821;' 'const ACCOUNT_ID = 4821; const all = process.env;'
red bundle-exposure "a variable read in a module" $A/src/shared/locale.ts 'export const LOCALE' 'export const KEY = process.env.EXPO_PUBLIC_API_BASE_URL; export const LOCALE'
red bundle-exposure "the app config read at run time" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'export const EXTRA = Constants.expoConfig; export const REQUEST_TIMEOUT_MS'
# ---- dynamic code and secrets
red no-dynamic-code "eval" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'export const E = eval("1"); export const REQUEST_TIMEOUT_MS'
red no-dynamic-code "new Function" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'export const F = new Function("return 1"); export const REQUEST_TIMEOUT_MS'
red no-dynamic-code "a dynamic require" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'export const R = require(name); export const REQUEST_TIMEOUT_MS'
red no-dynamic-code "a dynamic import" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'export const I = import(name); export const REQUEST_TIMEOUT_MS'
red no-dynamic-code "console output" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'console.log(1); export const REQUEST_TIMEOUT_MS'
green "console named in a comment and a string" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' "// console.log(1) is refused
export const NOTE = 'console.log(1)';
export const REQUEST_TIMEOUT_MS"
FAKEKEY="AK""IA""1234567890ABCDEF" # assembled at run time: no key-shaped literal in any tracked file
red no-secrets "an AWS key id" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' "export const K = '${FAKEKEY}'; export const REQUEST_TIMEOUT_MS"
FAKEPEM="-----BEG""IN PRIV""ATE KEY-----" # assembled at run time, like FAKEKEY
red no-secrets "a private key block in a config file" $A/app.json '"name": "Account",' "\"name\": \"Account\", \"k\": \"${FAKEPEM}\","
red no-secrets "AsyncStorage in source" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'export const S = AsyncStorage; export const REQUEST_TIMEOUT_MS'
red no-secrets "a WebView in source" $A/src/features/account/ErrorNotice.tsx "import { View } from 'react-native';" "import { View, WebView } from 'react-native';"
red no-secrets "a link API in source" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'export const L = Linking; export const REQUEST_TIMEOUT_MS'
red no-secrets "an update API in source" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'export const U = Updates.reloadAsync; export const REQUEST_TIMEOUT_MS'
red no-secrets "a plain http URL outside the config" $A/src/StartupError.tsx "const TEXT:" "const U = 'http://api.example.test';
const TEXT:"
red no-secrets "the secure store loses its accessibility level" $A/src/shared/expoSecureStore.ts 'keychainAccessible: WHEN_UNLOCKED_THIS_DEVICE_ONLY' 'keychainAccessible: undefined'
# ---- lint-config
red lint-config "inline config allowed" $A/eslint.config.js 'noInlineConfig: true' 'noInlineConfig: false'
red lint-config "the env-by-name selectors are not applied to the entry" $A/eslint.config.js "...NO_RAW_COLOUR, ...ENV_BY_NAME] } }," "...NO_RAW_COLOUR] } },"
red lint-config "the ui zone is gone" $A/eslint.config.js '{ files: ['"'"'src/ui/**'"'"'], rules: { '"'"'no-restricted-imports'"'"': ['"'"'error'"'"', { patterns: [...EVERYWHERE, ...ZONES.ui] }] } },' ''
red lint-config "the console ban is gone" $A/eslint.config.js "const GLOBALS = ['console', 'fetch'" "const GLOBALS = ['fetch'"
red lint-config "the hooks rules are gone" $A/eslint.config.js "  reactHooks.configs.flat.recommended,
" ""
red lint-config "the AsyncStorage restriction is gone" $A/eslint.config.js "'@react-native-async-storage/*', " ""
red lint-config "the Expo preset is used (it cannot be installed)" $A/eslint.config.js "import tseslint from 'typescript-eslint';" "import tseslint from 'typescript-eslint';
import expoPreset from 'eslint-config-expo/flat.js';"
# ---- metro and babel
red metro-babel "a custom watch folder" $A/metro.config.cjs 'module.exports = getDefaultConfig(__dirname);' 'const c = getDefaultConfig(__dirname);
c.watchFolders = ["/x"];
module.exports = c;'
red metro-babel "an environment-inlining plugin" $A/babel.config.cjs "return { presets: ['babel-preset-expo'] };" "return { presets: ['babel-preset-expo'], plugins: ['transform-inline-environment-variables'] };"
# ---- budget
red budget "a class with no budget" $A/scripts/budget.json '"json": 300' '"png": 300'
red budget "a zero budget" $A/scripts/budget.json '"hbc": 1080000' '"hbc": 0'
red budget "the gate stops failing" $A/scripts/bundle-check.ts 'process.exit(findings.length === 0 ? 0 : 1)' 'process.exit(0)'
red budget "the export is no longer offline" $A/scripts/bundle-check.ts "EXPO_OFFLINE: '1'" "EXPO_OFFLINE: '0'"
red budget "one platform is not exported" $A/scripts/bundle-check.ts "const PLATFORMS = ['android', 'ios'];" "const PLATFORMS = ['android'];"
red budget "the canary scan is gone" $A/scripts/bundle-check.ts 'findings.push(...scanCanary' 'findings.push(...[]'
red budget "the budget comparison is gone" $A/scripts/bundle-check.ts 'findings.push(...overBudget(largest, budgets));' ''
red budget "a secret pattern is dropped" $A/scripts/bundle-rules.ts "  ['JSON web token'," "  ['x',"
red budget "the dev markers are dropped" $A/scripts/bundle-rules.ts "'react-refresh', " ''
# ---- maestro
red maestro "a flow points at a missing testID" $A/e2e/maestro/account-retry.yaml 'id: retry-button' 'id: retry-btn'
red maestro "a flow names another app" $A/e2e/maestro/account-ready.yaml 'appId: com.example.accountmobile' 'appId: com.example.other'
red maestro "a flow runs a script" $A/e2e/maestro/account-ready.yaml '- launchApp:' '- runScript: x.js
- launchApp:'
red maestro "a flow opens a link" $A/e2e/maestro/startup-error.yaml '- launchApp:' '- openLink: https://x.test
- launchApp:'
redfile maestro "a flow is removed (fewer than four)" "rm $A/e2e/maestro/account-refresh.yaml"
red maestro "the testID leaves the source" $A/src/features/account/AccountSummary.tsx 'testID="refresh-button"' 'testID="refresh"'
# ---- screen layout (every top-level screen is a Screen: safe area, page background, scrolling), font scaling
red screen-layout "the start-up error leaves Screen" $A/src/StartupError.tsx '<Screen testID="startup-error">' '<View testID="startup-error">'
red screen-layout "the crash screen leaves Screen" $A/src/AppBoundary.tsx '<Screen testID="crash">' '<View testID="crash">'
red screen-layout "the app uses SafeAreaView itself" $A/src/App.tsx '<Screen testID="app-frame">' '<SafeAreaView testID="app-frame"><Screen>'
red screen-layout "Screen stops painting the page background" $A/src/ui/Screen.tsx 'backgroundColor: theme.color.surface.page' 'backgroundColor: undefined'
red screen-layout "Screen loses its scroll view" $A/src/ui/Screen.tsx '<ScrollView testID=' '<View testID='
red screen-layout "font scaling switched off" $A/src/ui/AppText.tsx '<Text {...rest}' '<Text allowFontScaling={false} {...rest}'
red screen-layout "font size multiplier capped" $A/src/ui/AppText.tsx '<Text {...rest}' '<Text maxFontSizeMultiplier={1} {...rest}'
red screen-layout "the screen test stops rendering the dark appearance" $A/test/Screen.test.tsx "['light', 'dark'] as const" "['light'] as const"
red guard "the screen-root rule is dropped" $A/test/support/rules.ts "  'screen-root': (f, l) =>" "  'screen-root-gone': (f, l) =>"
red guard "the font-scaling rule loses its fixture" $A/test/guard.test.ts "'font-scaling': {" "'font-scaling-x': {"
# ---- the widened rules
red design-tokens "a raw colour on any *Color property" $A/src/features/account/ErrorNotice.tsx 'borderRadius: theme.radius.md,' "borderRadius: theme.radius.md, borderTopColor: 'red',"
red design-tokens "a raw colour on a Color prop" $A/src/ui/Button.tsx '<ActivityIndicator testID="button-spinner" color={color}' '<ActivityIndicator testID="button-spinner" color="red"'
red design-tokens "a numeric colour" $A/src/features/account/ErrorNotice.tsx 'borderRadius: theme.radius.md,' 'borderRadius: theme.radius.md, tintColor: 0xff0000ff,'
red design-tokens "processColor outside the token module" $A/src/features/account/ErrorNotice.tsx 'borderRadius: theme.radius.md,' 'borderRadius: theme.radius.md, shadowColor: processColor(x),'
red no-dynamic-code "an alias of console" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'const c = console; c.log(1); export const REQUEST_TIMEOUT_MS'
red no-dynamic-code "an alias of fetch" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'const f = fetch; export const REQUEST_TIMEOUT_MS'
red no-dynamic-code "a beacon" $A/src/shared/config.ts 'export const REQUEST_TIMEOUT_MS' 'navigator.sendBeacon("u"); export const REQUEST_TIMEOUT_MS'
red lint-config "the restricted globals are gone" $A/eslint.config.js "const GLOBALS = ['console', 'fetch', 'XMLHttpRequest', 'WebSocket']" "const GLOBALS = ['console']"
red lint-config "the colour selectors are gone" $A/eslint.config.js '...NO_RAW_COLOUR],
      '"'"'no-restricted-globals'"'"'' '],
      '"'"'no-restricted-globals'"'"''
red no-skip "a chained focus (test.concurrent.only)" $A/test/config.test.ts "it('accepts an https address'" "it.concurrent.only('accepts an https address'"
red docs "the scan limits are not stated in the module README" $V/README.md 'split across strings' 'split in two'
red docs "the scan limits are not stated in the unit README" $A/README.md 'without word anchors' 'with anchors'
red docs "the device checklist is gone" $V/README.md '## Check on a device' '## Notes'
# ---- tests discipline
red provenance "a test without the header" $A/test/Button.test.tsx '// provenance: candidate;' '// note: candidate;'
red no-skip "a skipped test" $A/test/config.test.ts "it('accepts an https address'" "it.skip('accepts an https address'"
red no-skip "a focused test" $A/test/config.test.ts "it('accepts an https address'" "it.only('accepts an https address'"
red no-skip "passWithNoTests true" $A/jest.config.cjs 'passWithNoTests: false' 'passWithNoTests: true'
red no-skip "the jest-expo preset is gone" $A/jest.config.cjs "preset: 'jest-expo'" "preset: 'react-native'"
red guard "a rule loses its fixture" $A/test/guard.test.ts "'no-skip': {" "'no-skip-x': {"
red guard "a rule is dropped" $A/test/support/rules.ts "  'raw-colour': (f, l) =>" "  'raw-colour-gone': (f, l) =>"
red guard "a rule the guard must keep is renamed (env-by-name)" $A/test/support/rules.ts "  'env-by-name': (f, l) => {" "  'env-by-name-x': (f, l) => {"
# ---- sdk compat
red sdk-compat "the compat test stops reading the SDK's own table" $A/test/sdk-compat.test.ts 'bundledNativeModules.json' 'bundled.json'
red sdk-compat "the packages that matter are no longer listed" $A/test/sdk-compat.test.ts "for (const n of ['react', 'react-native'," "for (const n of ['react-native-x',"
# ---- docs, defaults, cards
red docs "the Not proven section is gone" $V/README.md '## Not proven' '## Unproven'
red docs "the device claim is softened" $V/README.md 'No run on a device or a simulator' 'A run on a device was not needed'
red docs "the parity table is gone" $V/README.md '| Aspect | React `Button` (web) | React Native `Button`' '| Aspect | A | B'
red docs "the security table is gone" $V/README.md '## Security posture' '## Posture'
red docs "the Expo preset reason is gone" $V/README.md 'eslint-config-expo' 'the preset'
red docs "the unit README stops naming the app the mobile client" $A/README.md 'this app is the mobile client' 'this app is the one'
red default-react "the module README stops saying React is the default" $V/README.md '**The default frontend of a new repository is still React (`web-react`).**' '**Mobile is the default.**'
red default-react "monorepo-root README" prod-new/modules/monorepo-root/README.md 'React (`web-react`) remains the default frontend' 'React Native is the default frontend'
red default-react "the card" prod-architect/cards/ui-rendering-model-choice.md 'React stays the default' 'Mobile is the default'
red cards "the rendering card loses the module" prod-architect/cards/ui-rendering-model-choice.md 'tools: web-react, web-vue, design-system, mobile-react-native' 'tools: web-react, web-vue, design-system'
red cards "the local-first card loses the module" prod-architect/cards/local-first-client-data.md 'tools: web-react, web-vue, db-postgres, mobile-react-native' 'tools: web-react, web-vue, db-postgres'
red cards "the local-first card loses its Alternatives line" prod-architect/cards/local-first-client-data.md '[tools: mobile-react-native]' ''
# ---- no schedule, tsconfig
redfile no-schedule "a workflow with a cron" "mkdir -p $V/.github/workflows && printf 'on:\n  schedule:\n    - cron: \"0 0 * * *\"\n' > $V/.github/workflows/x.yml"
red no-schedule "a trigger block in a unit file" $A/e2e/maestro/account-ready.yaml 'tags:' 'schedule:
  - cron: x
tags:'
red tsconfig "the strict base is not extended" $A/tsconfig.json '"extends": "../../tsconfig.base.json",' ''
red tsconfig "strict switched off" $A/tsconfig.json '"skipLibCheck": true' '"skipLibCheck": true, "strict": false'
red tsconfig "the e2e folder leaves the check" $A/tsconfig.json '"e2e", ' ''
red tsconfig "the JSX transform changes" $A/tsconfig.json '"jsx": "react-jsx"' '"jsx": "react-native"'

# ---- the check refuses a missing module (rc 2), and the selftest's own filter and count
if want "usage: a directory with no module.json is refused with rc 2"; then
  if [ -d "$W" ]; then mkdir -p "$W/empty/prod-new/modules/mobile-react-native"; bash "$CHECK" "$W/empty/prod-new/modules/mobile-react-native" >/dev/null 2>&1; rc=$?; else rc=2; fi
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
