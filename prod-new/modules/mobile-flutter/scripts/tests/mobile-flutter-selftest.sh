#!/usr/bin/env bash
# mobile-flutter-selftest.sh: drives mobile-flutter-check.sh against a hermetic fixture of the module and the sibling files it reads (green control), then
# against one mutation per rule. Every mutation asserts that it APPLIED EXACTLY ONCE (a vacuous edit is a failure) and that the check goes RED with that
# rule's name; honest variants (a harmless edit) must stay GREEN. No flutter, no docker, no network, seconds.
#   SELFTEST_CHECK=PATH      run another copy of the check
#   SELFTEST_ONLY=REGEX      run only the cases whose label matches; fails when it matches none
#   SELFTEST_COUNT_ONLY=1    print `would run: N ok` (the number of cases a full run counts as ok) and stop; counted by the SAME case calls
# Final line: `<N> ok, <M> failed`. Exit 0 all ok, 1 a case failed, 2 cannot run.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD="$(cd "$HERE/../.." && pwd)"
MODS="$(cd "$MOD/.." && pwd)"
REPO="$(cd "$MODS/../.." && pwd)"
CHECK="${SELFTEST_CHECK:-$MOD/scripts/mobile-flutter-check.sh}"
CNT="${SELFTEST_COUNT_ONLY:-}"
ONLY="${SELFTEST_ONLY:-}"
V=prod-new/modules/mobile-flutter
A=$V/apps/mobile-flutter
DS=prod-new/modules/design-system
WR=prod-new/modules/web-react
pass=0; failed=0; N=0; MATCHED=0
ok() { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); echo "FAIL $1${2:+ -- $2}"; }
if [ -z "$CNT" ]; then
  W="$(mktemp -d "${TMPDIR:-/tmp}/mobile-flutter-selftest.XXXXXX")" || exit 2
  trap 'rm -rf -- "$W"' EXIT
  FIX="$W/fix"; mkdir -p "$FIX"
  # ONE pristine fixture: the module and the sibling files the check reads. Every case copies it; nothing writes the live tree.
  ( cd "$REPO" && tar -c "$V" \
      "$DS/packages/tokens/src/json" "$DS/packages/ui/src/components/Button/Button.tsx" \
      "$WR/packages/api-client/src/errors.ts" "$WR/packages/api-client/src/schemas/account.ts" "$WR/packages/api-client/fixtures" \
      "$WR/apps/web/src/config.ts" "$WR/apps/web/e2e/flows.yaml" ) | ( cd "$FIX" && tar -x ) || { echo "cannot build the fixture" >&2; exit 2; }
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
}
# control: the unmutated fixture is GREEN (every red above is only meaningful because this is)
if want "control: the unmutated fixture is green"; then
  newcase; out="$(chk "$C")"; rc=$?
  if [ "$rc" = 0 ] && grep -q '^mobile-flutter-check: [0-9]* rules, 0 findings$' <<<"$out"; then ok; else bad "control" "rc=$rc: $(head -c 400 <<<"$out")"; fi
fi
PS=$A/pubspec.yaml
LK=$A/pubspec.lock
IL=$A/image.lock
WRP=$A/gates/in-flutter.sh
AUD=$A/gates/audit.sh
TK=$A/lib/tokens/tokens.dart
BTN=$A/lib/ui/button.dart
README=$V/README.md
WF=$V/.github/workflows/mobile-flutter.yml
MK=$A/Makefile
STEPS=$A/gates/steps.sh
# ---- closed world, module.json
redfile closed-world "a file outside the list" "echo x > $A/lib/extra.dart"
redfile closed-world "a listed file is gone" "rm $A/lib/log.dart"
redfile closed-world "a build output directory" "mkdir -p $A/.dart_tool && echo x > $A/.dart_tool/package_config.json"
red module-json "the id" $V/module.json '"id": "mobile-flutter",
  "requires"' '"id": "mobile-x",
  "requires"'
red module-json "requires" $V/module.json '"requires": ["monorepo-root"]' '"requires": ["monorepo-root", "design-system"]'
red module-json "the language" $V/module.json '"language": "dart"' '"language": "ts"'
red module-json "the placement" $V/module.json '"apps/**": "root"' '"apps/**": "unit"'
# ---- manifest, deny list, lock file, pins
red manifest "a caret" $PS 'http: 1.6.0' 'http: ^1.6.0'
red manifest "an extra runtime dependency" $PS '  http: 1.6.0' '  http: 1.6.0
  collection: 1.19.1'
red manifest "the sdk range" $PS 'sdk: ">=3.14.0 <3.15.0"' 'sdk: ">=3.14.0 <4.0.0"'
red manifest "a path dependency" $PS '  http: 1.6.0' '  http: 1.6.0
  local_thing:
    path: ../x'
red manifest "dependency_overrides" $PS 'flutter:
  uses-material-design: false' 'dependency_overrides:
  http: 1.5.0
flutter:
  uses-material-design: false'
red deny-list "shared_preferences" $PS '  http: 1.6.0' '  http: 1.6.0
  shared_preferences: 2.5.3'
red deny-list "a web view" $PS '  http: 1.6.0' '  http: 1.6.0
  webview_flutter: 4.10.0'
red deny-list "a state container" $PS '  http: 1.6.0' '  http: 1.6.0
  provider: 6.1.5'
red deny-list "a transitive denied package in the lock" $LK '  http:
' '  shared_preferences:
    dependency: transitive
    description:
      name: shared_preferences
      sha256: "0000000000000000000000000000000000000000000000000000000000000000"
      url: "https://pub.dev"
    source: hosted
    version: "2.5.3"
  http:
'
redfile lockfile "no lock file" "rm $LK"
red lockfile "the lock disagrees with pubspec.yaml" $LK 'version: "1.6.0"' 'version: "1.5.0"'
red lockfile "a package hosted elsewhere" $LK 'sha256: "87721a4a50b19c7f1d49001e51409bddc46303966ce89a65af4f4e6004896412"
      url: "https://pub.dev"' 'sha256: "87721a4a50b19c7f1d49001e51409bddc46303966ce89a65af4f4e6004896412"
      url: "https://example.test"'
red lockfile "a package from git" $LK '    source: hosted
    version: "1.6.0"' '    source: git
    version: "1.6.0"'
red lockfile "a package with no hash" $LK 'sha256: "87721a4a50b19c7f1d49001e51409bddc46303966ce89a65af4f4e6004896412"' 'sha: "87721a4a50b19c7f1d49001e51409bddc46303966ce89a65af4f4e6004896412"'
red pins "the README pins block" $README 'http 1.6.0' 'http 1.5.0'
red pins "a missing pin" $README 'flutter_lints 6.0.0
' ''
# ---- image pins
red image-pin "the base without a digest" $IL 'BASE_IMAGE=debian:13-slim@sha256:' 'BASE_IMAGE=debian:13-slim@sha999:'
red image-pin "a short archive hash" $IL 'FLUTTER_ARCHIVE_SHA256=4ad17fc8462fbcef2ba19ff4a78c0a16b7147fde1add8578e267ea62cdb92678' 'FLUTTER_ARCHIVE_SHA256=4ad17fc8462fbcef2ba19ff4a78c0a16b7147fde1add8578e267ea62cdb9267'
red image-pin "the audit image without a digest" $IL 'OSV_IMAGE=ghcr.io/google/osv-scanner:v2.7.1@sha256:' 'OSV_IMAGE=ghcr.io/google/osv-scanner:v2.7.1@sha1:'
red image-pin "the Flutter version moves away from pubspec" $IL 'FLUTTER_VERSION=3.50.1' 'FLUTTER_VERSION=3.50.2'
red image-pin "an unpinned FROM" $A/image/Dockerfile 'FROM ${BASE_IMAGE} AS fetch' 'FROM debian:13-slim AS fetch'
red image-pin "the archive checksum is dropped" $A/image/Dockerfile 'ADD --checksum=sha256:${FLUTTER_ARCHIVE_SHA256} ' 'ADD '
red image-pin "the image installs the Android SDK" $A/image/Dockerfile 'RUN git config --global' 'RUN sdkmanager --licenses && git config --global'
# ---- the wrapper and the audit gate
red wrapper "no cidfile" $WRP '--cidfile "$cidd/cid" ' ''
red wrapper "privileged" $WRP '--cap-drop ALL' '--privileged --cap-drop ALL'
red wrapper "removal by name" $WRP 'docker rm -f "$id" >/dev/null 2>&1 || true; fi
}' 'docker rm -f "$name" >/dev/null 2>&1 || true; fi
}'
red wrapper "sources writable" $WRP '-v "$unit:/src:ro"' '-v "$unit:/src"'
red wrapper "a fixed container name" $WRP '[ -z "$name" ] || args+=(--name "$name")' 'args+=(--name b72fl-fixed)'
red wrapper "online by default" $WRP 'net="${IN_FLUTTER_NETWORK:-none}"' 'net="${IN_FLUTTER_NETWORK:-bridge}"'
red wrapper "the 64-hex validation" $AUD 'if [[ $id =~ ^[0-9a-f]{64}$ ]]; then' 'if [[ -n $id ]]; then'
red wrapper "the audit container has no cpu limit" $AUD '--cpus 1 --memory' '--memory'
red audit-gate "the control is dropped" $AUD '--control)' '--ctl)'
red audit-gate "the control lock stops holding the vulnerable version" $A/gates/audit-control/pubspec.lock 'version: "3.3.7"' 'version: "3.3.8"'
red audit-gate "an unreachable database counts as clean" $AUD 'case "$rc" in 0)' 'case "$rc" in 0|2)'
# ---- telemetry, analysis
red telemetry "analytics left on" $WRP 'FLUTTER_SUPPRESS_ANALYTICS=true' 'FLUTTER_SUPPRESS_ANALYTICS=false'
red telemetry "dart analytics left on" $WRP 'DART_SUPPRESS_ANALYTICS=true' 'DART_SUPPRESS_ANALYTICS=false'
red analysis "strict-casts off" $A/analysis_options.yaml 'strict-casts: true' 'strict-casts: false'
red analysis "a rule lowered to ignore" $A/analysis_options.yaml '    dead_code: error' '    dead_code: ignore'
red analysis "paths excluded" $A/analysis_options.yaml '  errors:' '  exclude: [lib/**]
  errors:'
red analysis "infos no longer fatal" $STEPS 'flutter analyze --fatal-infos --fatal-warnings' 'flutter analyze'
red analysis "an ignore comment in the app" $A/lib/log.dart 'void logEvent(LogEvent event) {' '// ignore: avoid_print
void logEvent(LogEvent event) {'
# ---- tokens: equality with the design system's source
red tokens "a drifted colour" $TK 'static const Color actionPrimaryDefault = Color(0xFF2559C4);' 'static const Color actionPrimaryDefault = Color(0xFF2559C5);'
red tokens "a drifted spacing" $TK 'static const double insetMd = 16.0;' 'static const double insetMd = 17.0;'
red tokens "a drifted radius" $TK 'static const double md = 8.0;' 'static const double md = 9.0;'
red tokens "a drifted weight" $TK 'static const FontWeight medium = FontWeight.w500;' 'static const FontWeight medium = FontWeight.w600;'
red tokens "a drifted duration" $TK 'Duration(milliseconds: 480)' 'Duration(milliseconds: 481)'
red tokens "a missing token" $TK '  // color.text.link
  static const Color textLink = Color(0xFF1C46A0);
' ''
red tokens "an extra token" $TK 'abstract final class DsSpace {' 'abstract final class DsSpace {
  // space.inset.xxl
  static const double insetXxl = 64.0;'
red tokens "a dark colour drifted" $TK 'static const Color surfacePage = Color(0xFF11151B);' 'static const Color surfacePage = Color(0xFF11151C);'
red tokens "the design system's own source changes (a drift the app has not followed)" $DS/packages/tokens/src/json/primitives.json '"600": { "$value": "#2559c4" }' '"600": { "$value": "#2559c5" }'
red tokens "the design system's spacing changes" $DS/packages/tokens/src/json/primitives.json '"4": { "$value": "1rem" }' '"4": { "$value": "1.25rem" }'
green "the design system's description text changes (no value moves)" $DS/packages/tokens/src/json/primitives.json 'Layer 1. Raw scales.' 'Layer 1. Raw scales, reworded.'
red palette "a role assigned the wrong token" $A/lib/ui/palette.dart '    textPrimary: DsLightColors.textPrimary,' '    textPrimary: DsLightColors.textSecondary,'
red palette "a role assigned from the other theme" $A/lib/ui/palette.dart '    textPrimary: DsDarkColors.textPrimary,' '    textPrimary: DsLightColors.textPrimary,'
# ---- design rules, security rules, layers
red raw-colour "a raw colour in a widget" $A/lib/ui/text.dart 'class DsText extends StatelessWidget {' 'const Color rawRed = Color(0xFFFF0000);
class DsText extends StatelessWidget {'
red raw-colour "a Material colour" $A/lib/ui/text.dart 'class DsText extends StatelessWidget {' 'final Object rawBlue = Colors.blue;
class DsText extends StatelessWidget {'
red magic-number "a font size" $A/lib/ui/text.dart 'fontSize: DsFontSize.sm,' 'fontSize: 13,'
red magic-number "a padding" $A/lib/features/account/account_screen.dart 'padding: const EdgeInsets.all(DsSpace.insetLg),' 'padding: const EdgeInsets.all(20),'
red magic-number "a radius" $BTN 'borderRadius: BorderRadius.circular(DsRadius.md),' 'borderRadius: BorderRadius.circular(6),'
green "a token used where a number was" $A/lib/ui/text.dart 'fontSize: DsFontSize.sm,' 'fontSize: DsFontSize.xs,'
red no-dynamic-code "mirrors" $A/lib/log.dart "import 'package:flutter/foundation.dart';" "import 'dart:mirrors';
import 'package:flutter/foundation.dart';"
red plain-storage "shared preferences in the source" $A/lib/log.dart "import 'package:flutter/foundation.dart';" "import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';"
red no-secret-define "a define that says it is a secret" $A/lib/main.dart "String.fromEnvironment('API_BASE_URL')" "String.fromEnvironment('API_BASE_URL') + const String.fromEnvironment('API_TOKEN')"
red no-secret-define "a define read outside main.dart" $A/lib/shared/config.dart "const List<String> allowedDefineNames" "const String other = String.fromEnvironment('API_BASE_URL');
const List<String> allowedDefineNames"
red platform-manifests "cleartext allowed" $A/android/app/src/main/AndroidManifest.xml 'android:usesCleartextTraffic="false"' 'android:usesCleartextTraffic="true"'
red platform-manifests "an extra permission" $A/android/app/src/main/AndroidManifest.xml '<uses-permission android:name="android.permission.INTERNET" />' '<uses-permission android:name="android.permission.INTERNET" />
    <uses-permission android:name="android.permission.CAMERA" />'
red platform-manifests "backup allowed" $A/android/app/src/main/AndroidManifest.xml 'android:allowBackup="false"' 'android:allowBackup="true"'
red platform-manifests "ATS relaxed" $A/ios/Runner/Info.plist '<key>LSRequiresIPhoneOS</key>' '<key>NSAppTransportSecurity</key><dict><key>NSAllowsArbitraryLoads</key><true/></dict>
    <key>LSRequiresIPhoneOS</key>'
red platform-manifests "a plain http literal" $A/lib/shared/config.dart "const List<String> allowedDefineNames" "const String plain = 'http://api.example.test';
const List<String> allowedDefineNames"
red platform-manifests "the release build loses obfuscation" $MK '--obfuscate --split-debug-info=build/symbols' '--split-debug-info=build/symbols'
red layers "a feature imports another feature" $A/lib/features/startup/startup_error_screen.dart "import '../../shared/config.dart';" "import '../account/account_source.dart';
import '../../shared/config.dart';"
red layers "ui imports data" $A/lib/ui/text.dart "import 'palette.dart';" "import '../data/account.dart';
import 'palette.dart';"
red layers "data imports ui" $A/lib/data/base_url.dart 'const int _maxUrlLength = 2048;' "import '../ui/palette.dart';
const int _maxUrlLength = 2048;"
green "an import inside the same layer" $A/lib/ui/button.dart "import 'palette.dart';" "import 'palette.dart';
import 'text.dart';"
# ---- the contract with the web client, the Button, the fixtures
red contract "an error reason added" $A/lib/data/api_error.dart 'enum NetworkReason { abort, timeout, failed }' 'enum NetworkReason { abort, timeout, failed, refused }'
red contract "an issue code dropped" $A/lib/data/api_error.dart 'enum IssueCode { type, format, range, unknownKey, other }' 'enum IssueCode { type, format, range, unknownKey }'
red contract "the decimal limit moves" $A/lib/data/account.dart 'const int maxDecimalLength = 128;' 'const int maxDecimalLength = 64;'
red contract "the decimal pattern moves" $A/lib/data/account.dart "r'^-?(0|[1-9][0-9]*)(\\.[0-9]+)?\$'" "r'^-?[0-9]+(\\.[0-9]+)?\$'"
red contract "the currency pattern moves" $A/lib/data/account.dart "r'^[A-Z]{3}\$'" "r'^[A-Za-z]{3}\$'"
red contract "a 404 stops being not-found" $A/lib/data/api_error.dart 'if (status == 404) {' 'if (status == 405) {'
red contract "the timeout moves" $A/lib/data/api_client.dart 'Duration(seconds: 10)' 'Duration(seconds: 30)'
red contract "cancellation is dropped" $A/lib/data/api_client.dart 'abortTrigger: abortTrigger' 'abortTrigger: Completer<void>().future'
red contract "the race against the deadline is dropped" $A/lib/data/api_client.dart 'return await Future.any(' 'return await Future.value('
red button-parity "a variant added" $BTN 'enum ButtonVariant { primary, secondary, destructive }' 'enum ButtonVariant { primary, secondary, destructive, ghost }'
red button-parity "a size dropped" $BTN 'enum ButtonSize { sm, md, lg, xl }' 'enum ButtonSize { sm, md, lg }'
red button-parity "loading no longer reports disabled" $BTN 'enabled: _active,' 'enabled: widget.onPressed != null,'
red button-parity "the busy hint is gone" $BTN 'hint: widget.loading ? busyHint : null,' ''
red button-parity "the icon is exposed to assistive technology" $BTN 'ExcludeSemantics' 'Semantics'
red fixtures-sync "a fixture drifts" $A/test/fixtures/account-get.200.json '"displayName": "Operating account"' '"displayName": "Other account"'
red fixtures-sync "web-react's fixture changes" $WR/packages/api-client/fixtures/account-get.404.json '"status": 404' '"status": 410'
# ---- tests discipline, guard, flows
red provenance "a test without the header" $A/test/format_test.dart '// provenance: candidate;' '// note: candidate;'
red provenance "a header without a ttl" $A/test/config_test.dart 'ttl: 2027-06-30; ' ''
red no-skip "a skipped test" $A/test/format_test.dart "test('groups the integer part" "test(skip: true, 'groups the integer part"
red no-skip "the pipe through the reporter is dropped" $STEPS 'flutter test --machine | dart tool/test_report.dart' 'flutter test'
red no-skip "the reporter accepts zero tests" $A/tool/test_report.dart 'passed > 0 &&
      ' ''
red no-skip "the tools' red controls are not run" $STEPS 'dart tool/test_report.dart --self-check && dart tool/bundle_check.dart --self-check' 'true'
red guard "a rule loses its fixture" $A/test/guard_test.dart "  'raw-colour': (
    bad:" "  'raw-colour-x': (
    bad:"
red guard "a rule is dropped" $A/test/support/rules.dart "  'magic-number': (Files f)" "  'magic-number-gone': (Files f)"
red guard "the real-source test is gone" $A/test/guard_test.dart 'the real source obeys every rule' 'the source is fine'
red flows "a flow without a test" $A/test/account_screen_test.dart '  // @flow:F4
' ''
red flows "a tag for an unlisted flow" $A/test/account_screen_test.dart '  // @flow:F4' '  // @flow:F9'
red flows "the flows drift from the web app's" $A/acceptance/flows.yaml '  - id: F6' '  - id: F7'
# ---- budget, CI path, schedule, docs
red budget "a budget key is gone" $A/budget.json '"restGzip"' '"restGzipX"'
red budget "the budget check is dropped from the build step" $STEPS 'dart tool/bundle_check.dart build/web budget.json' 'true'
red budget "the secret scan is gone from the tool" $A/tool/bundle_check.dart 'final List<RegExp> secretPatterns' 'final List<RegExp> otherPatterns'
red ci-path "the audit is not run by CI" $WF 'make audit' 'make guard'
red ci-path "the 110 s limit is gone" $MK 'GATE_TIMEOUT ?= timeout 110' 'GATE_TIMEOUT ?='
red ci-path "check-fast loses a gate" $MK 'check-fast: format analyze test selftest-tools' 'check-fast: format analyze test'
red no-schedule "a cron in the workflow" $WF 'on:
  pull_request:' 'on:
  schedule:
    - cron: "0 3 * * *"
  pull_request:'
redfile no-schedule "a schedule in another yaml" "printf 'schedule:\n  - cron: x\n' >> $A/acceptance/flows.yaml"
red no-schedule "an action pinned by a tag" $WF 'actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683 # v4.2.2
        with:
          persist-credentials: false
      - name: build the toolchain image
        run: make image
      - name: restore packages (the one step with network)' 'actions/checkout@v4
        with:
          persist-credentials: false
      - name: build the toolchain image
        run: make image
      - name: restore packages (the one step with network)'
red no-schedule "a write permission" $WF 'permissions:
  contents: read' 'permissions:
  contents: write'
red docs "the Not proven section is gone" $README '## Not proven' '## Unproven'
red docs "the parity table is gone" $README '| Aspect | Design-system `Button` (React / CSS) | Dart `Button`' '| Aspect | A | B'
red docs "a source is no longer cited" $README 'https://google.github.io/osv-scanner' 'https://example.test/osv'
red docs "the device-run limit is no longer stated" $README 'no device or emulator run' 'a device run is optional'
red docs "the registration section is gone" $README '## Registration' '## Notes'

# ---- the check refuses a missing module (rc 2), the emit mode, and the selftest's own filter and count
if want "usage: a directory with no module.json is refused with rc 2"; then
  if [ -d "$W" ]; then mkdir -p "$W/empty/prod-new/modules/mobile-flutter"; bash "$CHECK" "$W/empty/prod-new/modules/mobile-flutter" >/dev/null 2>&1; rc=$?; else rc=2; fi
  [ "$rc" = 2 ] && ok || bad "usage" "rc=$rc"
fi
if want "emit-tokens prints exactly the vendored file"; then
  out="$(cd "$FIX/$V/.." && python3 -I -B "$FIX/$V/scripts/mobile_flutter_check.py" --emit-tokens 2>&1)"
  if [ "$out" = "$(cat "$FIX/$TK")" ]; then ok; else bad "emit-tokens" "the generated file differs from lib/tokens/tokens.dart"; fi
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
