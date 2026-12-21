#!/usr/bin/env bash
# mobile-swift-selftest.sh: drives mobile-swift-check.sh against a hermetic fixture of the module and the sibling files it reads (green
# control), then against one mutation per rule. Every mutation asserts that it APPLIED EXACTLY ONCE (a vacuous edit is a failure) and that
# the check goes RED with that rule's name; honest variants (a harmless edit) must stay GREEN. No swift, no docker, no network, seconds.
#   SELFTEST_CHECK=PATH      run another copy of the check
#   SELFTEST_ONLY=REGEX      run only the cases whose label matches; fails when it matches none
#   SELFTEST_COUNT_ONLY=1    print `would run: N ok` (the number of cases a full run counts as ok) and stop; counted by the SAME case calls
# Final line: `<N> ok, <M> failed`. Exit 0 all ok, 1 a case failed, 2 cannot run.
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MOD="$(cd "$HERE/../.." && pwd)"
MODS="$(cd "$MOD/.." && pwd)"
REPO="$(cd "$MODS/../.." && pwd)"
CHECK="${SELFTEST_CHECK:-$MOD/scripts/mobile-swift-check.sh}"
CNT="${SELFTEST_COUNT_ONLY:-}"
ONLY="${SELFTEST_ONLY:-}"
V=prod-new/modules/mobile-swift
A=$V/apps/mobile-swift
DS=prod-new/modules/design-system/packages/tokens/src/json
WR=prod-new/modules/web-react
pass=0; failed=0; N=0; MATCHED=0
ok() { pass=$((pass + 1)); }
bad() { failed=$((failed + 1)); echo "FAIL $1${2:+ -- $2}"; }
if [ -z "$CNT" ]; then
  W="$(mktemp -d "${TMPDIR:-/tmp}/mobile-swift-selftest.XXXXXX")" || exit 2
  trap 'rm -rf -- "$W"' EXIT
  FIX="$W/fix"; mkdir -p "$FIX"
  # ONE pristine fixture: the module and the sibling files the check reads. Every case copies it; nothing writes the live tree.
  ( cd "$REPO" && tar -c --exclude=.build --exclude=.cache --exclude=.swiftpm "$V" \
      "$DS/primitives.json" "$DS/color.semantic.json" "$DS/dimensions.json" \
      "$WR/packages/api-client/fixtures/account-get.200.json" "$WR/packages/api-client/fixtures/account-get.404.json" \
      "$WR/packages/api-client/fixtures/account-get.502.json" "$WR/apps/web/src/ErrorNotice.tsx" ) | ( cd "$FIX" && tar -x ) || { echo "cannot build the fixture" >&2; exit 2; }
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
[ -n "$CNT" ] || cat > "$W/edit_all.py" <<'PY'
import sys
path, old, new = sys.argv[1], sys.argv[2], sys.argv[3]
text = open(path, encoding="utf-8").read()
if text.count(old) < 1:
    print("APPLIED 0"); sys.exit(3)
open(path, "w", encoding="utf-8").write(text.replace(old, new))
print("APPLIED %d" % text.count(old))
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
red() { # <rule> <label> <file under the fixture> <old> <new>: the edit applies exactly once and the check goes RED naming the rule
  want "$1 $2" || return 0
  newcase
  local out rc
  out="$(python3 -I -B "$W/edit.py" "$C/$3" "$4" "$5")" || { bad "$1 $2" "the mutation did not apply exactly once ($out)"; return 0; }
  out="$(chk "$C")"; rc=$?
  if [ "$rc" = 1 ] && grep -q "^FAIL $1: " <<<"$out"; then ok; else bad "$1 $2" "rc=$rc, no 'FAIL $1:' line: $(head -c 300 <<<"$out")"; fi
  if [ "$rc" = 1 ] && grep -q "^FAIL $1: " <<<"$out"; then echo "MUTATION-RED: $1 $2"; fi
}
redall() { # <rule> <label> <file> <old> <new>: like red, for a mutation that must change EVERY occurrence (at least one)
  want "$1 $2" || return 0
  newcase
  local out rc
  out="$(python3 -I -B "$W/edit_all.py" "$C/$3" "$4" "$5")" || { bad "$1 $2" "the mutation did not apply ($out)"; return 0; }
  out="$(chk "$C")"; rc=$?
  if [ "$rc" = 1 ] && grep -q "^FAIL $1: " <<<"$out"; then ok; else bad "$1 $2" "rc=$rc, no 'FAIL $1:' line: $(head -c 300 <<<"$out")"; fi
  if [ "$rc" = 1 ] && grep -q "^FAIL $1: " <<<"$out"; then echo "MUTATION-RED: $1 $2"; fi
}
green() { # <label> <file> <old> <new>: an honest edit (it applies once) leaves the check GREEN
  want "green $1" || return 0
  newcase
  local out rc
  out="$(python3 -I -B "$W/edit.py" "$C/$2" "$3" "$4")" || { bad "green $1" "the edit did not apply exactly once ($out)"; return 0; }
  out="$(chk "$C")"; rc=$?
  if [ "$rc" = 0 ]; then ok; else bad "green $1" "rc=$rc: $(head -c 300 <<<"$out")"; fi
}
redfile() { # <rule> <label> <shell command run in the copy>: for a mutation that is not a text edit (a file added or removed)
  want "$1 $2" || return 0
  newcase
  ( cd "$C" && eval "$3" ) >/dev/null 2>&1 || { bad "$1 $2" "the setup command failed"; return 0; }
  local out rc
  out="$(chk "$C")"; rc=$?
  if [ "$rc" = 1 ] && grep -q "^FAIL $1: " <<<"$out"; then ok; else bad "$1 $2" "rc=$rc: $(head -c 300 <<<"$out")"; fi
  if [ "$rc" = 1 ] && grep -q "^FAIL $1: " <<<"$out"; then echo "MUTATION-RED: $1 $2"; fi
}
P=$A/Package.swift
TK=$A/Sources/DesignTokens/Tokens.swift
SC=$A/Sources/App/AccountScreen.swift

# ---- the control: the unmodified fixture is green
if want "control: the live module is green"; then
  out="$(chk "$FIX")"; rc=$?
  if [ "$rc" = 0 ] && grep -q '^mobile-swift-check: 26 rules, 0 findings$' <<<"$out"; then ok; else bad "control" "rc=$rc: $(head -c 300 <<<"$out")"; fi
fi
# ---- closed-world
redfile closed-world "a stray file" "echo x > $V/stray.txt"
redfile closed-world "a required file removed" "rm $A/Sources/Core/Account.swift"
redfile closed-world "a build directory in the module" "mkdir -p $A/.build && echo x > $A/.build/x"
redfile closed-world "a lockfile appears" "echo '{}' > $A/Package.resolved"
# ---- module.json
red module-json "requires loses design-system" $V/module.json '"requires": ["monorepo-root", "design-system"]' '"requires": ["monorepo-root"]'
red module-json "placement adds packages" $V/module.json '"apps/**": "root"' '"apps/**": "root", "packages/**": "root"'
red module-json "the language changes" $V/module.json '"language": "swift"' '"language": "ts"'
red module-json "scripts are no longer excluded" $V/module.json '"README.md",
    "scripts/**"' '"README.md"'
red module-json "a slot appears" $V/module.json '"slots": {}' '"slots": {"X": {"literal": "x"}}'
# ---- pins and image
red pins "README image differs from image.lock" $V/README.md 'image swift:6.4.3-noble@sha256:2bc2' 'image swift:6.4.3-noble@sha256:2bc3'
red pins "tools version differs" $P '// swift-tools-version: 6.2' '// swift-tools-version: 6.3'
red pins "language mode 5" $P 'swiftLanguageModes: [.v6]' 'swiftLanguageModes: [.v5]'
red pins "the toolchain version in the README moves" $V/README.md 'swift 6.4.3
image' 'swift 6.4.4
image'
red image-pin "a floating tag" $A/image.lock 'swift:6.4.3-noble@sha256' 'swift:latest@sha256'
red image-pin "a short digest" $A/image.lock 'sha256:2bc2056cd84d930f86b8a292858f7696b0e469e95d06cd74f4a542666dd32222' 'sha256:2bc2056c'
red image-pin "a tag without a digest" $A/image.lock '@sha256:2bc2056cd84d930f86b8a292858f7696b0e469e95d06cd74f4a542666dd32222' ''
# ---- package
red package "the first dependency" $P 'dependencies: [],' 'dependencies: [.package(url: "https://example.test/x.git", exact: "1.0.0")],'
red package "warnings are not errors on one target" $P '.target(name: "Core", swiftSettings: strict)' '.target(name: "Core")'
red package "unsafeFlags" $P '.treatAllWarnings(as: .error),' '.treatAllWarnings(as: .error), .unsafeFlags(["-Onone"]),'
red package "Core depends on Data" $P '.target(name: "Core", swiftSettings: strict)' '.target(name: "Core", dependencies: ["Data"], swiftSettings: strict)'
red package "App depends on Data" $P '.target(name: "App", dependencies: ["Presentation", "DesignTokens"]' '.target(name: "App", dependencies: ["Presentation", "DesignTokens", "Data"]'
red package "the guard target is gone" $P '.testTarget(name: "GuardTests", swiftSettings: strict),' ''
redfile dependencies "a Package.resolved is committed" "echo '{}' > $A/Package.resolved"
red dependencies "the README drops the zero-dependency statement" $V/README.md 'ZERO third-party packages: `dependencies: []`' 'No packages: `dependencies: []`'
# ---- layering
red layering "Core imports Foundation" $A/Sources/Core/Account.swift '/// One account, as the API contract' 'import Foundation

/// One account, as the API contract'
red layering "Data imports Presentation" $A/Sources/Data/Transport.swift 'import Foundation' 'import Foundation
import Presentation'
red layering "the views import Data" $A/Sources/App/RootView.swift '  import Presentation' '  import Data
  import Presentation'
red layering "DesignTokens imports Core" $TK '// VENDORED' 'import Core
// VENDORED'
green "a comment that names a forbidden import" $A/Sources/Core/Account.swift '/// One account, as the API contract' '// import Foundation is refused here
/// One account, as the API contract'
# ---- tokens
red tokens "a colour drifts" $TK 'actionPrimaryDefault = TokenColor(hex: 0x2559C4)' 'actionPrimaryDefault = TokenColor(hex: 0x2559C5)'
red tokens "a length drifts" $TK 'static let md: Double = 40  // token controlHeight.md' 'static let md: Double = 44  // token controlHeight.md'
red tokens "the design system moves a colour" $DS/primitives.json '"600": { "$value": "#2559c4" }' '"600": { "$value": "#2559c5" }'
red tokens "the design system moves a dimension" $DS/dimensions.json '"md": { "$value": "2.5rem" }' '"md": { "$value": "2.75rem" }'
red tokens "a vendored token is removed" $TK '    public static let md: Double = 40  // token controlHeight.md
' ''
red tokens "a token outside the wanted set" $TK '  public enum Radius {' '  public enum Extra {
    public static let x: Double = 3  // token radius.xl
  }
  public enum Radius {'
red tokens "the dark theme drifts" $TK 'public enum Dark {
    public static let actionPrimaryDefault = TokenColor(hex: 0x' 'public enum Dark {
    public static let actionPrimaryDefault = TokenColor(hex: 0x1'
red token-sync "a hand edit that keeps the values" $TK '// VENDORED from' '// (hand edit) VENDORED from'
# ---- wrapper
W_=$A/gates/in-swift.sh
red wrapper "the network defaults to the bridge" $W_ 'net="${SWIFT_NETWORK:-none}"' 'net="${SWIFT_NETWORK:-bridge}"'
red wrapper "the sources are writable" $W_ '-v "$unit:/src:ro"' '-v "$unit:/src"'
red wrapper "the cidfile is dropped" $W_ '--cidfile "$cidd/cid" ' ''
red wrapper "removal by name" $W_ 'docker rm -f "$id" >/dev/null 2>&1 || true' 'docker rm -f "${IN_SWIFT_NAME}-$$" >/dev/null 2>&1 || true'
red wrapper "a stop by name" $W_ 'build="$(cd "$build" && pwd -P)"' 'build="$(cd "$build" && pwd -P)"
docker stop b72sw-x'
red wrapper "the id is not validated" $W_ '[[ $id =~ ^[0-9a-f]{64}$ ]]' '[[ -n $id ]]'
red wrapper "privileged" $W_ '--cap-drop ALL' '--privileged --cap-drop ALL'
red wrapper "the docker socket" $W_ '-v "$build:/build"' '-v /var/run/docker.sock:/var/run/docker.sock -v "$build:/build"'
red wrapper "TERM is no longer forwarded" $W_ "trap 'on_signal 143' TERM" "trap 'exit 143' TERM"
red wrapper "the exit code is dropped" $W_ 'exit "$rc"' 'exit 0'
red wrapper "the image digest is not validated" $W_ '@sha256:[0-9a-f]{64}$' '@sha256:[0-9a-f]+$'
red wrapper "the memory limit goes" $W_ '--memory 6g ' ''
red wrapper "the cidfile may sit inside the unit" $W_ 'case "$(cd "$cidd" && pwd -P)/" in' 'case "x/" in'
# ---- gates
red gates "warnings no longer errors in build" $A/Makefile 'build $(SCRATCH) -Xswiftc -warnings-as-errors' 'build $(SCRATCH)'
red gates "lint is no longer strict" $A/Makefile 'format lint --strict --recursive' 'format lint --recursive'
red gates "lint skips the shell" $A/Makefile 'Sources Tests Xcode Package.swift' 'Sources Tests Package.swift'
red gates "a gate leaves the wrapper" $A/Makefile 'SWIFT := gates/in-swift.sh swift' 'SWIFT := swift'
red gates "check-fast loses lint" $A/Makefile 'check-fast: lint build' 'check-fast: build'
red gates "verify loses the tests" $A/Makefile 'verify: check-fast test' 'verify: check-fast'
red gates "gates is no longer verify" $A/Makefile 'gates: verify' 'gates: build'
red gates "the test gate loses its timeout" $A/Makefile 'timeout 590 $(SWIFT) test' '$(SWIFT) test'
# ---- workflow
WF=$V/.github/workflows/mobile-swift.yml
red workflow "write permission" $WF 'contents: read' 'contents: write'
red workflow "an action by tag" $WF 'actions/checkout@11bd71901bbe5b1630ceea73d27597364c9af683' 'actions/checkout@v4'
red workflow "a macOS runner" $WF 'runs-on: ubuntu-latest' 'runs-on: macos-15'
red workflow "credentials persist" $WF 'persist-credentials: false' 'persist-credentials: true'
red workflow "the gates are not run" $WF 'run: make gates' 'run: echo skipped'
red no-schedule "a cron" $WF 'on:
  pull_request:' 'on:
  schedule:
    - cron: "0 3 * * *"
  pull_request:'
# ---- views (thin)
red views "a comparison in a view" $SC 'switch viewState.kind {' 'let same = viewState.title == viewState.detail
        switch viewState.kind {'
red views "a ternary" $SC 'Text(viewState.heading)' 'Text(viewState.heading.isEmpty ? "a" : "b")'
red views "a filter in a view" $SC 'ForEach(viewState.rows,' 'ForEach(viewState.rows.filter { $0.text == "x" },'
red views "a numeric literal" $SC '.padding(Tokens.Space.insetMd)' '.padding(8)'
red views "a raw colour" $SC '.background(Color(token: palette.surfacePage))' '.background(Color.red)'
red views "a plain if" $SC 'if let retry = viewState.retry {' 'if viewState.title.isEmpty {'
red views "an unknown intent" $SC 'await intents.refresh() } }
            }' 'await intents.resetAll() } }
            }'
red views "a view-state kind is not drawn" $SC 'case .empty:' 'case .emptyx:'
red views "string interpolation" $SC 'Text(viewState.heading)' 'Text("\(viewState.heading)")'
red views "the file is not wrapped" $A/Sources/App/Style.swift '#if canImport(SwiftUI)' '#if os(iOS)'
red views "a view reads the model beyond the protocols" $A/Sources/App/RootView.swift 'model.observe {' 'model.secret.observe {'
green "a comment in a view that names logic" $SC 'struct AccountScreen: View {' '// no if/else/for here, only switch; a == b is not allowed either
  struct AccountScreen: View {'
red views "a where clause on a case" $SC 'case .empty:' 'case .empty where viewState.heading:'
red views "a nil-coalescing operator" $SC 'Text(viewState.heading)' 'Text(viewState.heading ?? viewState.title)'
red views "a tuple switch subject" $SC 'switch viewState.kind {' 'switch (viewState.kind, viewState.heading) {'
red views "an unspaced ternary" $SC 'Text(viewState.heading)' 'Text(viewState.heading ?viewState.title: viewState.heading)'
red views "a prefix not" $A/Sources/App/ButtonView.swift '.disabled(state.isInert)' '.disabled(!state.isInert)'
red views "a force unwrap" $SC 'if let retry = viewState.retry {' 'if let retry = viewState.retry! {'
red views "a string method" $SC 'Text(viewState.heading)' 'Text(viewState.heading.uppercased())'
red views "dropLast" $SC 'Text(viewState.heading)' 'Text(viewState.heading.dropLast())'
red views "hasPrefix" $SC 'case .empty:' 'case .empty where viewState.heading.hasPrefix("x"):'
red views "reversed" $SC 'ForEach(viewState.rows,' 'ForEach(viewState.rows.reversed(),'
red views "a range" $SC 'Text(viewState.heading)' 'Text(viewState.heading...viewState.title)'
red views "a Task closure with a second statement" $SC 'Task { await intents.refresh() } }
        switch' 'Task { await intents.refresh(); await intents.load() } }
        switch'
red views "the root closure changes" $A/Sources/App/RootView.swift 'await model.load()' 'await model.refresh()'
red theme "a view hard-codes the light theme" $SC '.background(Color(token: palette.surfacePage))' '.background(Color(token: Tokens.Light.surfacePage))'
red theme "the screen stops reading the colour scheme" $SC '@Environment(\.colorScheme) private var colorScheme' ''
red theme "the Button hard-codes a theme" $A/Sources/Presentation/ButtonViewState.swift 'let palette = Theme.palette(appearance)' 'let palette = Theme.palette(.light)'
red theme "the resolver loses the dark tokens" $A/Sources/Presentation/Palette.swift 'Tokens.Dark.surfaceRaised' 'Tokens.Light.surfaceRaised'
red a11y "a field nothing renders" $A/Sources/App/A11y.swift '.accessibilityHint(data.hint)' ''
red a11y "the announcement is not posted" $A/Sources/App/A11y.swift 'AccessibilityNotification.Announcement(announcement.text).post()' 'announcement.text.count'
red a11y "a view posts its own notification" $SC 'Text(viewState.heading)' 'Text(viewState.heading).accessibilityIdentifier(AccessibilityNotification.x)'
red xcode-products "the shell imports a target that is no product" $A/Xcode/KeychainTokenStore.swift '  import Core' '  import Data'
red xcode-products "a product is removed" $P '    .library(name: "Core", targets: ["Core"]),' ''
red security "the device family is not iPhone only" $A/Config/Info.plist '<integer>1</integer>' '<integer>2</integer>'
red security "CFBundleExecutable is gone" $A/Config/Info.plist '<key>CFBundleExecutable</key>' '<key>CFBundleExecutableX</key>'
red xcode-shell "the model is built in body" $A/Xcode/MobileSwiftApp.swift '        switch built {' '        let again = Composition.makeAccountModel(baseURL: "", accountId: 1)
        switch built {'
red xcode-shell "the Keychain deletes before it adds" $A/Xcode/KeychainTokenStore.swift 'var attributes = KeychainTokenStore.base()' 'SecItemDelete(KeychainTokenStore.base() as CFDictionary)
        var attributes = KeychainTokenStore.base()'
red xcode-shell "a locked device is no longer mapped" $A/Xcode/KeychainTokenStore.swift 'case errSecInteractionNotAllowed: return .interactionNotAllowed' 'case errSecInteractionNotAllowed: return .other'
red docs "the check-on-a-Mac list loses the products item" $V/README.md '1. **The package'"'"'s library products**' '1. **The package**'
red docs "the check-on-a-Mac list loses the delegate item" $V/README.md 'The delegate'"'"'s Sendable near-miss' 'The delegate'
red views "a condition list in an if" $SC 'if let retry = viewState.retry {' 'if let retry = viewState.retry, case .error = viewState.kind {'
red views "a case clause after a comma" $SC 'if let retry = viewState.retry {' 'if case .error = viewState.kind, let retry = viewState.retry {'
red views "a call to a global function" $SC 'Text(viewState.heading)' 'Text(max(viewState.heading, viewState.title))'
green "a comment that names a condition list" $SC 'struct AccountScreen: View {' '// if let a = b, case .c = d is refused
  struct AccountScreen: View {'
red availability "String(validating:)" $A/Sources/Data/JSONValue.swift 'let text = String(decoding: out, as: UTF8.self)' 'let text = String(validating: out, as: UTF8.self) ?? ""'
red availability "Synchronization" $A/Sources/Data/ApiClient.swift 'import Foundation' 'import Foundation
import Synchronization'
red availability "Task with a name" $A/Sources/Data/ApiClient.swift 'let transport = self.transport' 'let transport = self.transport
    let named = Task(name: "x") { 1 }'
red availability "the declared minimum is lowered" $P '.iOS(.v17)' '.iOS(.v16)'
green "Accessibility is allowed in the accessibility adapter only" $A/Sources/App/A11y.swift '  import Presentation' '  import Accessibility
  import Presentation'
red layering "Accessibility in another view" $A/Sources/App/RootView.swift '  import Presentation' '  import Accessibility
  import Presentation'
red xcode-shell "the adapter decides on its own" $A/Xcode/KeychainTokenStore.swift 'TokenFlow.save(token, backend: Backend())' 'TokenWrite.done'
red xcode-shell "a duplicate is no longer mapped" $A/Xcode/KeychainTokenStore.swift 'case errSecDuplicateItem: return .duplicate' 'case errSecDuplicateItem: return .other'
red xcode-shell "the flow stops retrying on a duplicate" $A/Sources/Core/TokenFlow.swift 'case .duplicate: return write(backend.update(data))' 'case .duplicate: return .failed'
red xcode-shell "the flow reads anything unknown as no token" $A/Sources/Core/TokenFlow.swift 'case .duplicate, .interactionNotAllowed, .other:
      return .unavailable' 'case .duplicate, .interactionNotAllowed, .other:
      return .none'
red docs "the check-on-a-Mac list loses the availability item" $V/README.md '0. **Availability errors first.**' '0. **Errors.**'
redall guard "the availability rule loses its fixtures" $A/Tests/GuardTests/GuardTests.swift 'rule: "availability"' 'rule: "availability-x"'
# ---- a11y
red a11y "a literal identifier in a view" $A/Sources/App/ButtonView.swift '.disabled(state.isInert)' '.disabled(state.isInert)
      .accessibilityIdentifier("raw")'
red a11y "the adapter applies something else" $A/Sources/App/A11y.swift 'accessibilityIdentifier(data.identifier)' 'accessibilityIdentifier(data.label)'
red a11y "a constant no test names" $A/Sources/Presentation/AccessibilityID.swift 'public static let screen = "account.screen"' 'public static let screen = "account.screen"
  public static let untested = "account.untested"'
red a11y "two constants share a value" $A/Sources/Presentation/AccessibilityID.swift '"account.heading"' '"account.screen"'
# ---- security
red security "an ATS exception" $A/Config/Info.plist '<key>UILaunchScreen</key>' '<key>NSAppTransportSecurity</key>
	<dict><key>NSAllowsArbitraryLoads</key><true/></dict>
	<key>UILaunchScreen</key>'
red security "an http endpoint in Info.plist" $A/Config/Info.plist 'https://api.example.test/v1' 'http://api.example.test/v1'
red security "an http endpoint in a source" $A/Sources/Data/ApiClient.swift 'public struct ApiClient: Sendable {' 'let legacy = "http://api.example.test"
public struct ApiClient: Sendable {'
red security "UserDefaults for a token" $A/Xcode/KeychainTokenStore.swift 'struct KeychainTokenStore: TokenStore {' 'struct KeychainTokenStore: TokenStore {
    private let legacy = UserDefaults.standard'
red security "print of a payload" $A/Sources/Data/ApiClient.swift 'let transport = self.transport' 'let transport = self.transport
    print(request)'
red security "a force try" $A/Sources/Data/ApiClient.swift 'let transport = self.transport' 'let transport = self.transport
    let forced = try! Result<Int, Error>.success(1).get()'
red security "a fatalError" $A/Sources/Data/ApiClient.swift 'let transport = self.transport' 'let transport = self.transport
    fatalError("x")'
red security "dynamic loading" $A/Sources/Data/ApiClient.swift 'let transport = self.transport' 'let transport = self.transport
    let h = dlopen("x", 1)'
red security "a key-shaped secret" $A/Sources/Data/ApiClient.swift 'public struct ApiClient: Sendable {' 'let k = "AKIA'"QQQQQQQQQQQQQQQQ"'"
public struct ApiClient: Sendable {'
red security "the Keychain class is not device-only" $A/Xcode/KeychainTokenStore.swift 'kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly' 'kSecAttrAccessibleAfterFirstUnlock'
red security "export compliance is dropped" $A/Config/Info.plist '<key>ITSAppUsesNonExemptEncryption</key>
	<false/>' ''
green "an https string and a comment that says http" $A/Sources/Data/Transport.swift 'import Foundation' 'import Foundation
// never http: only https://api.example.test'
# ---- privacy
red privacy "tracking on" $A/Config/PrivacyInfo.xcprivacy '<key>NSPrivacyTracking</key>
	<false/>' '<key>NSPrivacyTracking</key>
	<true/>'
red privacy "a key is missing" $A/Config/PrivacyInfo.xcprivacy '<key>NSPrivacyCollectedDataTypes</key>
	<array/>' ''
red privacy "the code uses an API the manifest does not declare" $A/Sources/Data/Transport.swift 'import Foundation' 'import Foundation
let boot = ProcessInfo.processInfo.systemUptime'
red privacy "the manifest declares an API the code does not use" $A/Config/PrivacyInfo.xcprivacy '<key>NSPrivacyAccessedAPITypes</key>
	<array/>' '<key>NSPrivacyAccessedAPITypes</key>
	<array><dict><key>NSPrivacyAccessedAPIType</key><string>NSPrivacyAccessedAPICategoryUserDefaults</string></dict></array>'
redfile privacy "no manifest" "rm $A/Config/PrivacyInfo.xcprivacy"
# ---- guard (the Swift guard must keep its rules, its fixtures and its live-tree tests)
red guard "a rule is dropped" $A/Tests/GuardTests/Rules.swift 'name: "no-force"' 'name: "no-force-gone"'
redall guard "a rule loses all its fixtures" $A/Tests/GuardTests/GuardTests.swift 'rule: "ats"' 'rule: "ats-x"'
red guard "the live-tree test is dropped" $A/Tests/GuardTests/GuardTests.swift 'func noFileRuleFindsAnything' 'func noFileRuleFindsAnythingGone'
redall guard "a tree rule is dropped" $A/Tests/GuardTests/TreeRules.swift '"view-contract"' '"view-contract-x"'
redall guard "a tree rule loses its bad fixtures" $A/Tests/GuardTests/GuardTests.swift 'rule: "intents"' 'rule: "intents-x"'
# ---- fixtures and wording (the web clients' contract)
red fixtures "the recorded 200 drifts" $A/Tests/DataTests/Fixtures.swift '"amount": "1234567.8900"' '"amount": "1234567.8901"'
red fixtures "the web fixture drifts" $WR/packages/api-client/fixtures/account-get.404.json '"account_not_found"' '"account_missing"'
red fixtures "the 502 page drifts" $A/Tests/DataTests/Fixtures.swift '502 Bad Gateway</title>' '502 Bad Gatewa</title>'
red wording "a title drifts" $A/Sources/Presentation/AccountViewState.swift 'title: "Account not found"' 'title: "Account missing"'
red wording "the web wording moves" $WR/apps/web/src/ErrorNotice.tsx "title: 'Cannot reach the server'" "title: 'Cannot reach the service'"
red wording "a detail drifts" $A/Sources/Presentation/AccountViewState.swift 'detail: "Nothing was loaded."' 'detail: "Nothing loaded."'
# ---- tests discipline
red no-skip "a disabled test" $A/Tests/CoreTests/MachineTests.swift '@Test func startsLoading() {' '@Test(.disabled("later")) func startsLoading() {'
red no-skip "a test hidden behind a platform check" $A/Tests/CoreTests/MachineTests.swift '@Suite("AccountMachine")' '#if os(macOS)
@Suite("AccountMachine")'
# ---- docs and shell
red docs "Not proven loses the views" $V/README.md '- **The SwiftUI views compile.**' '- **The views.**'
red docs "Not proven loses VoiceOver" $V/README.md 'Accessibility with VoiceOver' 'Accessibility'
red docs "Not proven loses the Keychain adapter" $V/README.md '- **The Keychain adapter**' '- **The key store**'
red docs "the macOS lane section is gone" $V/README.md '## The macOS lane (documentation, not a workflow)' '## Mac'
red docs "the app README loses the gates" $A/README.md 'make gates ' 'make all   '
red xcode-shell "@main moves into a package target" $A/Sources/App/RootView.swift '/// The root of the account screen' '@main struct X {}
  /// The root of the account screen'
red xcode-shell "the Keychain adapter is not guarded" $A/Xcode/KeychainTokenStore.swift '#if canImport(Security)' '#if true'
red xcode-shell "the shell loses its entry" $A/Xcode/MobileSwiftApp.swift '@main' '// main'

# ---- meta: the count hook equals the number of registered cases (registered LAST, BEFORE the count exit)
if want "meta: the count hook equals the number of cases"; then
  hook="$(env -u SELFTEST_ONLY SELFTEST_COUNT_ONLY=1 bash "${BASH_SOURCE[0]}" 2>&1 | sed -n 's/^would run: \([0-9]*\) ok$/\1/p')"
  if [ "$hook" = "$N" ]; then ok; else bad "meta count hook" "hook=$hook, registered=$N"; fi
fi
if [ -n "$CNT" ]; then echo "would run: $pass ok"; exit 0; fi
if [ -n "$ONLY" ] && [ "$MATCHED" = 0 ]; then echo "SELFTEST_ONLY=$ONLY matched no case" >&2; exit 2; fi
echo "$pass ok, $failed failed"
[ "$failed" = 0 ] && exit 0 || exit 1
