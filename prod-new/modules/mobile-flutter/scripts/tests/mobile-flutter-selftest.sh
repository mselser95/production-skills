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
  _td="${TMPDIR:-/tmp}"; W="$(mktemp -d "${_td%/}/mobile-flutter-selftest.XXXXXX")" || exit 2   # macOS TMPDIR ends in "/": T//x is a path the wrapper refuses (an empty component)
  trap 'rm -rf -- "$W"' EXIT
  FIX="$W/fix"; mkdir -p "$FIX"
  # ONE fixture copy: the module and the sibling files the check reads. The driver edits it in place and restores it after every case; nothing writes the live tree.
  ( cd "$REPO" && tar -c "$V" \
      "$DS/packages/tokens/src/json" "$DS/packages/ui/src/components/Button/Button.tsx" \
      "$WR/packages/api-client/src/errors.ts" "$WR/packages/api-client/src/schemas/account.ts" "$WR/packages/api-client/fixtures" \
      "$WR/apps/web/src/config.ts" "$WR/apps/web/e2e/flows.yaml" ) | ( cd "$FIX" && tar -x ) || { echo "cannot build the fixture" >&2; exit 2; }
fi
chk() { bash "$CHECK" "$1/$V" 2>&1; }
want() { # <label> -> 0 when this case should run (and registers it)
  N=$((N + 1))
  [ -z "$ONLY" ] || [[ $1 =~ $ONLY ]] || return 1
  MATCHED=$((MATCHED + 1))
  [ -z "$CNT" ] || { ok; return 1; }
  return 0
}
# The cases are RECORDED here and RUN by mobile_flutter_selftest.py in one process (one import of the check, one working copy of the fixture,
# the edited file restored after every case). A record is six NUL-separated fields: kind rule label file old new.
rec() { printf '%s\0%s\0%s\0%s\0%s\0%s\0' "$1" "$2" "$3" "$4" "$5" "$6" >> "$W/plan"; }
# red <rule> <label> <file under the fixture> <old> <new>: the edit applies exactly once and the check goes RED naming the rule
red() { want "$1 $2" || return 0; rec red "$1" "$2" "$3" "$4" "$5"; }
# green <label> <file> <old> <new>: an honest edit (it applies once) leaves the check GREEN
green() { want "green $1" || return 0; rec green "" "$1" "$2" "$3" "$4"; }
# redop <rule> <label> add|rm|append <file> [text]: for a mutation that is not a text edit (a file added, removed or appended to)
redop() { want "$1 $2" || return 0; rec op "$1" "$2" "$4" "$3" "${5:-}"; }
# control: the unmutated fixture is GREEN (every red below is only meaningful because this is)
if want "control: the unmutated fixture is green"; then rec control "" "control: the unmutated fixture is green" "" "" ""; fi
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
redop closed-world "a file outside the list" add $A/lib/extra.dart "x"
redop closed-world "a listed file is gone" rm $A/lib/log.dart
redop closed-world "a build output directory" add $A/.dart_tool/package_config.json "x"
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
redop lockfile "no lock file" rm $LK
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
red image-pin "the image installs the Android SDK" $A/image/Dockerfile 'RUN apt-get install -y --no-install-recommends xz-utils' 'RUN sdkmanager --licenses && apt-get install -y --no-install-recommends xz-utils'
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
red analysis "paths excluded" $A/analysis_options.yaml '    - ios/**' '    - ios/**
    - lib/**'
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
redop no-schedule "a schedule in another yaml" append $A/acceptance/flows.yaml "schedule:
  - cron: x
"
red no-schedule "an action pinned by a tag" $WF 'actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683 # v4.2.2' 'actions/checkout@v4'
red no-schedule "a write permission" $WF 'permissions:
  contents: read' 'permissions:
  contents: write'
red docs "the Not proven section is gone" $README '## Not proven' '## Unproven'
red docs "the parity table is gone" $README '| Aspect | Design-system `Button` (React / CSS) | Dart `Button`' '| Aspect | A | B'
red docs "a source is no longer cited" $README 'https://google.github.io/osv-scanner' 'https://example.test/osv'
red docs "the device-run limit is no longer stated" $README 'no device or emulator run' 'a device run is optional'
red docs "the registration section is gone" $README '## Registration' '## Notes'

# ---- review round 1: platform activity, tap target, theme resolver, rule bypasses, wrapper, image, workflow
MAN=$A/android/app/src/main/AndroidManifest.xml
red config-changes "the activity loses configChanges" $MAN 'android:configChanges="orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|locale|layoutDirection|fontScale|screenLayout|density|uiMode"' 'android:exported="true"'
red config-changes "configChanges loses uiMode (dark mode restarts the activity)" $MAN '|density|uiMode"' '|density"'
red config-changes "the stock launchMode is gone" $MAN 'android:launchMode="singleTop"' 'android:launchMode="standard"'
red config-changes "the stock taskAffinity is gone" $MAN 'android:taskAffinity=""' 'android:exported="true"'
red platform-manifests "the debug overlay allows another host" $A/android/app/src/debug/res/xml/network_security_config_debug.xml '>10.0.2.2<' '>api.example.test<'
red platform-manifests "the debug overlay gets a base config" $A/android/app/src/debug/res/xml/network_security_config_debug.xml '<domain-config' '<base-config cleartextTrafficPermitted="true"/>
    <domain-config'
red platform-manifests "the overlay no longer points at its config" $A/android/app/src/debug/AndroidManifest.xml '@xml/network_security_config_debug' '@xml/other'
redop platform-manifests "a cleartext config in the main source set" add $A/android/app/src/main/res/xml/n.xml '<network-security-config><domain-config cleartextTrafficPermitted="true"><domain>10.0.2.2</domain></domain-config></network-security-config>'
red platform-manifests "the main manifest points at a security config" $MAN 'android:usesCleartextTraffic="false">' 'android:usesCleartextTraffic="false" android:networkSecurityConfig="@xml/n">'
red tap-target "the platform minimum moves" $A/lib/ui/platform_metrics.dart '48.0' '44.0'
red tap-target "the button drops the minimum" $BTN 'minHeight: minTapTarget,' 'minHeight: DsControlHeight.md,'
red tap-target "the guideline assertions are gone" $A/test/button_test.dart 'meetsGuideline(androidTapTargetGuideline)' 'meetsGuideline(textContrastGuideline)'
red magic-number "a size outside the one platform constant" $A/lib/ui/spinner.dart 'static const double size = DsSpace.inlineMd;' 'static const double size = 17;
  static const Size box = Size.square(17);'
red theme-resolver "the error notice reads the light class" $A/lib/boundary.dart 'final palette = Palette.forContext(context);' 'final palette = Palette.forContext(context);
    const stale = DsLightColors.textPrimary;'
red theme-resolver "the error notice stops using the resolver" $A/lib/boundary.dart 'final palette = Palette.forContext(context);' 'final palette = Palette.light;'
red theme-resolver "the app host reads the dark class" $A/lib/app.dart 'final palette = Palette.forBrightness(' 'final stale = DsDarkColors.surfacePage;
    final palette = Palette.forBrightness('
red raw-colour "a decimal colour" $A/lib/ui/text.dart 'class DsText extends StatelessWidget {' 'const Color decimal = Color(4279312947);
class DsText extends StatelessWidget {'
red raw-colour "Color.from" $A/lib/ui/text.dart 'class DsText extends StatelessWidget {' 'final Color viaFrom = Color.from(alpha: 1, red: 0, green: 0, blue: 0);
class DsText extends StatelessWidget {'
red platform-manifests "Uri.http" $A/lib/shared/config.dart 'const List<String> allowedDefineNames' 'final Uri plainUri = Uri.http('"'"'x.test'"'"', '"'"'/'"'"');
const List<String> allowedDefineNames'
red platform-manifests "an upper-case HTTP scheme" $A/lib/shared/config.dart 'const List<String> allowedDefineNames' 'const String plainUpper = '"'"'HTTP://api.example.test'"'"';
const List<String> allowedDefineNames'
red layers "a conditional import into data from ui" $A/lib/ui/text.dart "import 'palette.dart';" "import 'palette.dart' if (dart.library.io) '../data/account.dart';"
red print "stdout in the app" $A/lib/shared/config.dart 'const List<String> allowedDefineNames' 'void leak() => stdout.writeln('"'"'x'"'"');
const List<String> allowedDefineNames'
red no-secret-define "a baked default on a define" $A/lib/main.dart "String.fromEnvironment('API_BASE_URL')" "String.fromEnvironment('API_BASE_URL', defaultValue: 'https://prod.example.test')"
red obfuscation "String.fromCharCodes" $A/lib/log.dart 'void logEvent(LogEvent event) {' 'final String hidden = String.fromCharCodes(<int>[104]);
void logEvent(LogEvent event) {'
red obfuscation "base64Decode" $A/lib/log.dart 'void logEvent(LogEvent event) {' 'final Object hidden = base64Decode('"'"'eA=='"'"');
void logEvent(LogEvent event) {'
red guard "the theme-resolver rule is dropped" $A/test/support/rules.dart "  'theme-resolver': (Files f)" "  'theme-resolver-gone': (Files f)"
red guard "the obfuscation fixture is dropped" $A/test/guard_test.dart "  'obfuscation': (
    bad:" "  'obfuscation-x': (
    bad:"
red work-dir "the work-dir validation is dropped" $WRP '"$unit"/.cache/*) ;;' '*) ;;'
red work-dir "the .git guard is dropped" $WRP '*/.git/*) echo' '*/never/*) echo'
red apt-snapshot "a malformed snapshot" $IL 'DEBIAN_SNAPSHOT=20261201T000000Z' 'DEBIAN_SNAPSHOT=20261201'
red apt-snapshot "a stage without the snapshot" $A/image/Dockerfile 'FROM ${BASE_IMAGE}
ARG FLUTTER_VERSION
ARG FLUTTER_ARCHIVE_SHA256
ARG DEBIAN_SNAPSHOT' 'FROM ${BASE_IMAGE}
ARG FLUTTER_VERSION
ARG FLUTTER_ARCHIVE_SHA256
ARG DEBIAN_SNAPSHOT_X'
red apt-snapshot "a malformed precache hash" $IL 'PRECACHE_TREE_SHA256=90c9' 'PRECACHE_TREE_SHA256=zzzz'
red apt-snapshot "the precache verification is dropped" $A/image/Dockerfile 'RUN --network=none /usr/local/bin/precache-verify.sh "$PRECACHE_TREE_SHA256"' 'RUN true'
red apt-snapshot "the build does not pass the snapshot" $WRP '--build-arg "DEBIAN_SNAPSHOT=$snapshot"' ''
red image-cache "the cache action is not pinned" $WF 'actions/cache/restore@1bd1e32a3bdc45362d1e726936510720a7c30a57' 'actions/cache/restore@v4'
red image-cache "the save step is gone" $WF "if: steps.image.outputs.built == 'true'" "if: always()"
red image-cache "restore-keys is gone" $WF '          restore-keys: |' '          restore-keys-x: |'
red image-cache "an actions write permission is added" $WF 'permissions:
  contents: read' 'permissions:
  contents: read
  actions: write'
red image-cache "the key ignores the Dockerfile" $WF "hashFiles('apps/mobile-flutter/image.lock', 'apps/mobile-flutter/image/Dockerfile') }}-\${{ github.run_id }}-\${{ github.run_attempt }}
          restore-keys: |" "hashFiles('apps/mobile-flutter/image.lock') }}-\${{ github.run_id }}-\${{ github.run_attempt }}
          restore-keys: |"
red image-cache "the manual delete step is no longer documented" $WF 'gh cache delete' 'gh cache remove'
red image-cache "the image is never loaded" $WF 'docker load -i "$IMAGE_TAR"' 'true'
red ci-path "a second job" $WF '      - name: dependency audit (needs the advisory database)
        run: make audit' '      - name: dependency audit (needs the advisory database)
        run: make audit
  second:
    runs-on: ubuntu-latest
    steps:
      - run: make check-fast'
red docs "the web-only note on the engine figure is gone" $README '(14500000; WEB ONLY, on disk:' '(14500000; engine:'
red docs "the analytics note is gone" $README 'analytics opt-out relies on the environment' 'analytics are off'
red docs "the obfuscation limit is not stated" $README 'out of the rules'"'"' reach' 'covered'
red docs "the ci selftest is not in the registration list" $README 'monorepo-root-ci-selftest.sh' 'x.sh'

# ---- review rounds 2 and 3: theme, bypasses, image pins, cache
red config-changes "the activity theme is gone" $MAN 'android:theme="@android:style/Theme.Light.NoTitleBar"' 'android:exported="true"'
red raw-colour "a Color.fromARGB tear-off" $A/lib/ui/text.dart 'class DsText extends StatelessWidget {' 'final Object tearOff = Color.fromARGB;
class DsText extends StatelessWidget {'
red raw-colour "Color.new" $A/lib/ui/text.dart 'class DsText extends StatelessWidget {' 'final Object tearNew = Color.new;
class DsText extends StatelessWidget {'
red raw-colour "a constant passed to Color(" $A/lib/ui/text.dart 'class DsText extends StatelessWidget {' 'const int rawValue = 0xFF112233;
final Color viaConstant = Color(rawValue);
class DsText extends StatelessWidget {'
red platform-manifests "adjacent string literals form an http address" $A/lib/shared/config.dart 'const List<String> allowedDefineNames' "final String joined = 'http' '://x.test';
const List<String> allowedDefineNames"
red raw-colour "HSLColor to a colour" $A/lib/ui/text.dart 'class DsText extends StatelessWidget {' 'final Color viaHsl = HSLColor.fromAHSL(1, 0, 0, 0).toColor();
class DsText extends StatelessWidget {'
red raw-colour "a MaterialColor" $A/lib/ui/text.dart 'class DsText extends StatelessWidget {' 'final Object viaSwatch = MaterialColor;
class DsText extends StatelessWidget {'
red platform-manifests "an interpolation into ://" $A/lib/shared/config.dart 'const List<String> allowedDefineNames' "const String scheme = 'http';
final String viaInterpolation = '\$scheme://x.test';
const List<String> allowedDefineNames"
red guard "the interpolation fixture is dropped" $A/test/guard_test.dart 'an interpolation into ://' 'an interpolation'
red print "a debugPrint tear-off" $A/lib/shared/config.dart 'const List<String> allowedDefineNames' 'final Object tearOff = debugPrint;
const List<String> allowedDefineNames'
red http-boundary "a prefixed HttpClient in ui" $A/lib/ui/text.dart 'class DsText extends StatelessWidget {' 'final Object c = io.HttpClient();
class DsText extends StatelessWidget {'
red http-boundary "HttpClient.new in ui" $A/lib/ui/text.dart 'class DsText extends StatelessWidget {' 'final Object c = HttpClient.new();
class DsText extends StatelessWidget {'
red http-boundary "package:http in a feature" $A/lib/features/startup/startup_error_screen.dart "import '../../shared/config.dart';" "import 'package:http/http.dart' as http;
import '../../shared/config.dart';"
red dart-io "dart:io with a prefix in ui" $A/lib/ui/text.dart "import 'palette.dart';" "import 'dart:io' as io;
import 'palette.dart';"
red dart-io "dart:io in shared" $A/lib/shared/remote.dart "import 'dart:async';" "import 'dart:async';
import 'dart:io';"
red guard "the profile-source-set fixture is dropped" $A/test/guard_test.dart 'cleartext in a profile source set' 'cleartext somewhere'
red guard "the release security-config fixture is dropped" $A/test/guard_test.dart 'a release network security config' 'a security config'
red guard "the dart:io fixture is dropped" $A/test/guard_test.dart 'dart:io without a prefix' 'dart:io'
red apt-snapshot "an http:// source in the Dockerfile" $A/image/Dockerfile 'ADD --checksum=sha256:${FLUTTER_ARCHIVE_SHA256} https://storage' 'ADD --checksum=sha256:${FLUTTER_ARCHIVE_SHA256} http://storage'
red apt-snapshot "a malformed InRelease pin" $IL 'DEBIAN_INRELEASE_SHA256=bfac' 'DEBIAN_INRELEASE_SHA256=zzzz'
red apt-snapshot "the build does not pass the InRelease pin" $WRP '--build-arg "DEBIAN_INRELEASE_SHA256=$inrelease"' ''
red apt-snapshot "TLS verification off beyond the bootstrap" $A/image/Dockerfile 'RUN apt-get install -y --no-install-recommends xz-utils' 'RUN apt-get -o Acquire::https::Verify-Peer=false install -y --no-install-recommends xz-utils'
red apt-snapshot "the expiry switch loses its reason" $A/image/Dockerfile 'AS fetch
ARG FLUTTER_VERSION
ARG FLUTTER_ARCHIVE_SHA256
ARG DEBIAN_SNAPSHOT
ARG DEBIAN_INRELEASE_SHA256
# apt reads a DATED snapshot of Debian'"'"'s signed archive over https (image.lock), and the InRelease index apt fetched is pinned by sha256 and checked
# before anything is installed. `Check-Valid-Until "false"` is needed only because a dated snapshot is necessarily past its validity window; it is
# safe HERE because the hash pin' 'AS fetch
ARG FLUTTER_VERSION
ARG FLUTTER_ARCHIVE_SHA256
ARG DEBIAN_SNAPSHOT
ARG DEBIAN_INRELEASE_SHA256
# apt reads a DATED snapshot of Debian'"'"'s signed archive over https (image.lock), and the InRelease index apt fetched is pinned by sha256 and checked
# before anything is installed. `Check-Valid-Until "false"` is needed only because a dated snapshot is necessarily past its validity window; it is
# safe because pinned'
red apt-snapshot "symlinks are no longer hashed" $A/image/precache-verify.sh 'find $roots -type l | while' 'find $roots -type f | while'
red apt-snapshot "HOME is no longer snapshotted" $A/image/precache-verify.sh 'roots="/opt/flutter $HOME"' 'roots="/opt/flutter"'
red apt-snapshot "the whole-filesystem net is dropped" $A/image/precache-verify.sh 'find / -xdev \( -path /proc' 'find /opt -xdev \( -path /proc'
red apt-snapshot "a removal is no longer limited to the preload archives" $A/image/precache-verify.sh "EXPECTED_REMOVED='^\$'" "EXPECTED_REMOVED='.'"
red apt-snapshot "the first-use step gets the network back" $A/image/Dockerfile 'RUN --network=none /usr/local/bin/precache-verify.sh' 'RUN /usr/local/bin/precache-verify.sh'
red apt-snapshot "the BuildKit frontend is not pinned" $A/image/Dockerfile '# syntax=docker/dockerfile:1@sha256:572cebbc2b15e6f84c077742952674889cb63cd5e9b80abdffcbe587b6f19183' '# syntax=docker/dockerfile:1'
red apt-snapshot "the offline pub step is dropped" $A/image/precache-verify.sh 'dart pub --directory /opt/flutter/packages/flutter_tools get --offline --example' 'true'
red apt-snapshot "the package archives are no longer preloaded" $A/image/precache-verify.sh 'dart pub cache preload /opt/flutter/.pub-preload-cache/*.tar.gz' 'true'
red apt-snapshot "the volatile-file exclusion is re-added on the files line" $A/image/precache-verify.sh 'find $roots -type f -print0 | sort -z > "$work/files0"' 'find $roots -type f -print0 | sort -z | grep -z -v -E "/\.cache/[^/]+-versions\.json$" > "$work/files0"'
red apt-snapshot "the volatile-file exclusion is re-added on the modes line" $A/image/precache-verify.sh "find \$roots -type f -printf '%m %p\\n' > \"\$work/modes\"" "find \$roots -type f -printf '%m %p\\n' | grep -v -E '-versions[.]json' > \"\$work/modes\""
red apt-snapshot "a line is deleted from the hashed content" $A/image/precache-verify.sh "| sort -k2 > \"\$work/hashes\"" "| sed '/generated/d' | sort -k2 > \"\$work/hashes\""
red apt-snapshot "a path is pruned from the snapshot" $A/image/precache-verify.sh ': > "$work/marker"' ': > "$work/marker"; find $roots -not -path "*/x" > /dev/null'
red apt-snapshot "a grep -v is added anywhere else" $A/image/precache-verify.sh ': > "$work/marker"' ': > "$work/marker"; grep -v x "$work/after" > /dev/null'
red apt-snapshot "the marker net no longer compares" $A/image/precache-verify.sh '-newer "$work/marker"' '-newer "$work/before"'
red apt-snapshot "the delta is no longer taken" $A/image/precache-verify.sh 'comm -13 "$work/before" "$work/after" > "$work/delta"' 'cp "$work/after" "$work/delta"'
red apt-snapshot "an unexpected path is no longer refused" $A/image/precache-verify.sh 'the first-use commands wrote files outside the expected set:' 'the first-use commands wrote files:'
red apt-snapshot "a vanished file is no longer refused" $A/image/precache-verify.sh 'gone="$(grep -v -E "$EXPECTED_REMOVED" "$work/removed.paths" || true)"' 'gone=""'
red image-cache "a corrupt cache entry is not removed" $WF 'rm -f "$IMAGE_TAR"' 'true'
red docs "the device checklist is gone" $README '## Check on a device' '## Later'
red docs "the cache trust statement is gone" $README 'trusted by its key and label only' 'trusted'

if [ -z "$CNT" ] && [ -s "$W/plan" ]; then
  res="$(python3 -I -B "$HERE/mobile_flutter_selftest.py" "$(dirname "$CHECK")" "$FIX" "$W/plan")" || { echo "the case driver crashed" >&2; exit 2; }
  grep '^FAIL ' <<<"$res"
  read -r _ okn badn <<<"$(grep '^RESULT ' <<<"$res")"
  pass=$((pass + okn)); failed=$((failed + badn))
fi

# ---- the check refuses a missing module (rc 2), the emit mode, and the selftest's own filter and count
if want "usage: a directory with no module.json is refused with rc 2"; then
  if [ -d "$W" ]; then mkdir -p "$W/empty/prod-new/modules/mobile-flutter"; bash "$CHECK" "$W/empty/prod-new/modules/mobile-flutter" >/dev/null 2>&1; rc=$?; else rc=2; fi
  [ "$rc" = 2 ] && ok || bad "usage" "rc=$rc"
fi
if want "emit-tokens prints exactly the vendored file"; then
  out="$(cd "$FIX/$V/.." && python3 -I -B "$FIX/$V/scripts/mobile_flutter_check.py" --emit-tokens 2>&1)"
  if [ "$out" = "$(cat "$FIX/$TK")" ]; then ok; else bad "emit-tokens" "the generated file differs from lib/tokens/tokens.dart"; fi
fi

# the wrapper's work-dir validation, run for real (dry run: no docker): the home directory, /, the unit, the cache root, a path with `..`,
# a .git component and a path outside the unit are refused with 2; a directory under .cache is accepted.
while IFS='|' read -r lbl pth; do
  if want "work-dir refuses IN_FLUTTER_WORK: $lbl"; then
    IN_FLUTTER_DRY=1 IN_FLUTTER_WORK="${pth//@FIX@/$FIX}" bash "$FIX/$WRP" true >/dev/null 2>&1; rc=$?
    [ "$rc" = 2 ] && ok || bad "work-dir" "$lbl gave rc=$rc"
  fi
done <<WD
the home directory|$HOME
the root|/
the unit itself|@FIX@/$A
the cache root|@FIX@/$A/.cache
a dot-dot component|@FIX@/$A/.cache/../x
a .git component|@FIX@/$A/.cache/.git
an empty component|@FIX@/$A/.cache/a//b
a path outside the unit|/var/tmp/x
WD
if want "work-dir accepts a directory under .cache"; then
  IN_FLUTTER_DRY=1 IN_FLUTTER_WORK="$FIX/$A/.cache/w" bash "$FIX/$WRP" true >/dev/null 2>&1; rc=$?
  rm -rf "$FIX/$A/.cache"
  [ "$rc" = 0 ] && ok || bad "work-dir" "a valid directory gave rc=$rc"
fi
# MUTATION CASES: one planted change per COPY of the check; the key fixture must go RED (the real check refuses it, the mutated copy accepts it).
# A mutation whose anchor is not found exactly once (in the check or in the fixture file), or that leaves the copy identical, FAILS loudly (no MUTATION-RED line).
mutant() { # mutant <name> <check old> <check new> <fixture file under the module> <fixture old> <fixture new>
  want "mutation $1" || return 0
  local d="$W/mut-$1" real=0 mut=0
  rm -rf "$d"; mkdir -p "$d/scripts" "$d/fix"
  cp "$(dirname "$CHECK")"/*.py "$d/scripts/"; cp -R "$FIX/." "$d/fix/"
  if ! OLD="$2" NEW="$3" F="$d/scripts/mobile_flutter_check.py" python3 -I -c '
import os,sys
f=os.environ["F"]; s=open(f).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
t=s.replace(o,os.environ["NEW"])
if t==s: sys.exit(3)
open(f,"w").write(t)' || ! OLD="$5" NEW="$6" F="$d/fix/$4" python3 -I -c '
import os,sys
f=os.environ["F"]; s=open(f).read(); o=os.environ["OLD"]
if s.count(o)!=1: sys.exit(3)
t=s.replace(o,os.environ["NEW"])
if t==s: sys.exit(3)
open(f,"w").write(t)'; then
    bad "mutation $1" "anchor not found exactly once (or the mutant is identical to the original)"; return 0
  fi
  bash "$CHECK" "$d/fix/$V" >/dev/null 2>&1 || real=1
  python3 -I -B "$d/scripts/mobile_flutter_check.py" "$d/fix/$V" >/dev/null 2>&1 && mut=1
  rm -rf "$d"
  if [ $real -eq 1 ] && [ $mut -eq 1 ]; then ok; echo "MUTATION-RED: $1"; else bad "mutation $1 not RED" "real refuses=$real, mutant accepts=$mut"; fi
}
# 1. the dependency_overrides refusal dropped -> a pubspec that overrides a pinned dependency would pass the manifest rule
mutant overrides-allowed 'if "dependency_overrides" in text:' 'if False:' $PS 'publish_to: none' 'publish_to: none
dependency_overrides:
  http: 1.6.0'
# 2. the cleartext-must-be-off test dropped -> a manifest that never says usesCleartextTraffic="false" would pass
mutant cleartext-off-not-required 'if not re.search(r'"'"'android:usesCleartextTraffic\s*=\s*"false"'"'"', man):' 'if False:' $A/android/app/src/main/AndroidManifest.xml 'android:usesCleartextTraffic="false"' ''
# 3. the no-backup test dropped -> a manifest that allows backup would pass
mutant backup-off-not-required 'if not re.search(r'"'"'android:allowBackup\s*=\s*"false"'"'"', man):' 'if False:' $A/android/app/src/main/AndroidManifest.xml 'android:allowBackup="false"' 'android:allowBackup="true"'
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
