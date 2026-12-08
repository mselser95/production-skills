# mobile-swift

The native iOS alternative to the web templates: ONE application, `apps/mobile-swift` (unit `mobile-swift`, `kind: app`, `language: swift`), the
same account screen as `apps/web` feature for feature (loading, ready, error and empty states, one action that is also the retry, a startup error),
over the SAME API contract as the web clients' shared `api-client` and styled by the SAME design tokens. Swift 6.4.3, Swift 6 language mode, Swift
Package Manager, SwiftUI for the views, ZERO third-party packages.

It exists for one design problem: **the gates of this repository run in Linux containers, and SwiftUI, UIKit, XCTest UI tests and the iOS SDK do
not exist on Linux.** So the package is cut so that everything that can be proven on Linux IS (the domain, the typed API client against a real
`URLSession`, the view models, every accessibility label and trait as data, the Button contract, the tokens, the layering, the security rules), and
the part that cannot is one small target of views, with no logic, tied to the tested part by checks. What is left unproven is listed under "Not
proven" and nowhere implied.

## Use

- `requires`: `monorepo-root` and `design-system` (the tokens are vendored from the design system's source and the module check compares them).
- No slot. The unit is `apps/mobile-swift`; the module also places one workflow, `.github/workflows/mobile-swift.yml`, at the root.
- In the assembled repository, in `apps/mobile-swift`: `make gates` (= `verify` = `check-fast` (lint, build) then `test`), or each target alone; `check-fast`, `test` and `verify` are the targets the root drives. Needs docker and nothing else: the
  Swift toolchain is the official image pinned by digest in `image.lock`, run by `gates/in-swift.sh` with `--network none`.
- The root's per-language matrix has a `swift` leg: the DECLARED language (`swift` in `repo.yaml`) decides how the root drives the unit: with `make`, not pnpm, and the root check requires a `Package.swift` and no `package.json` at the unit root and the leg runs
  `make check-fast` then `make test` in `apps/mobile-swift` (the two mandatory targets of an `app`), on the runner's Docker engine; this module's own workflow is the
  unit's separate CI.
- The default frontend of a new repository is unchanged (`web-react`); this is the choice a team makes on purpose for an iOS app.

## Layout and what each part proves on Linux

| Target | Holds | Proven on Linux by |
|---|---|---|
| `Core` | the account types, the state machine (loading / empty / error / success; one action), typed `ApiError` and its `ErrorView` table, money formatting by string arithmetic, the ports `AccountSource` and `TokenStore` (a read is `token`, `none` or `unavailable`: a locked device is not a signed-out user). Imports NOTHING | `CoreTests` (transitions incl. late answers and double taps, the HTTP status table, 15 money cases, the decimal grammar) |
| `Data` | the `Transport` port, `ApiClient` (URL building, deadline race, cancellation, strict response reading), the strict `AccountSchema`, a strict JSON parser (duplicate keys, trailing bytes, lone surrogates, depth over 32 and a number written `1.0` or `1e0` where an integer is required are refused), a response-size cap (1 MiB, typed `tooLarge`), `URLSessionTransport` | `DataTests`: real request building and real decoding against a scripted transport, the recorded fixtures, every schema issue, timeout and cancellation, and the real `URLSession` (through `FoundationNetworking`) against a `URLProtocol` stub: headers, status, failure mapping (the redirect-refusing delegate is NOT exercised: see Not proven) |
| `DesignTokens` | vendored values (colours as sRGB ints, lengths in points, times in seconds), `TokenColor` | `DesignTokensTests` + the module check's equality with the design system's source |
| `Presentation` | view models (plain Swift, no `ObservableObject`), state to view-state mapping, accessibility labels / values / traits / identifiers as DATA (`A11y`), the live announcement for each state change (`AccountViewMapper.announcement`), the theme resolver (`Theme.palette(.light / .dark)`, the ONLY file that names `Tokens.Light` / `Tokens.Dark`), the Button contract (`ButtonViewState`, its look is `style(appearance)`), wording, the composition root | `PresentationTests` (view-state per state, the retry, a second tap while loading, every wording, every identifier, the Button contract, every colour role of both themes against the design system's token, the contrast of the drawn pairs in both themes, the announcements) |
| `App` | the SwiftUI views, the ONLY code under `#if canImport(SwiftUI)` | NOT compiled on Linux (empty module there). Tied to the tested part by the thin-view and identifier rules below |
| `Xcode/` (not a package target) | the `@main` entry (model built once, in `init`) and the Keychain `TokenStore` adapter (a translator only: the decisions are `Core.TokenFlow`, tested on Linux: update first, add when missing, one more update when the add reports a duplicate, a locked device is `unavailable`, never `none`) | nothing on Linux; the module check reads them |
| `Tests/GuardTests` | the guard (rules with a bad and a good fixture each, then the live tree) | itself |

### The Button contract (the design system's, as testable logic)

Variants `primary` / `secondary` / `destructive`, sizes `sm` / `md` / `lg` / `xl`, `loading`, `disabled`. **While loading the control reports busy and
does not activate, whatever the caller passed** (`isBusy`, `!isEnabled`, spinner, `value: "Busy"`, trait `notEnabled`); the loading look is the
enabled look, the disabled look is another. Heights, paddings, radius, border and font size are token values in `ButtonStyleSpec`; the view draws them.

## Decisions

| Question | Choice | Why |
|---|---|---|
| Toolchain | Swift 6.4.3, official image `swift:6.4.3-noble` pinned BY DIGEST (index digest, so `amd64` and `arm64` share one pin) | the current stable release on swift.org's install page and the newest tag on the official Docker Hub repository |
| Language mode | Swift 6 (`swiftLanguageModes: [.v6]`, tools version 6.2), `ExistentialAny` on | strict concurrency is the DEFAULT in language mode 6: data-race errors are compile errors on Linux too. Measured: the Linux build caught `Sendable` mistakes in this very template |
| Warnings | `.treatAllWarnings(as: .error)` on every target (SwiftPM 6.2) AND `-Xswiftc -warnings-as-errors` in the gates | the manifest setting covers a bare `swift build`, the flag covers a target someone adds without it |
| Tests | Swift Testing (`import Testing`), shipped in the toolchain | no package to fetch (zero dependencies); parameterized `@Test(arguments:)` gives the case tables. XCTest is not used (it is only needed for UI tests, which Linux cannot run) |
| Formatter | `swift format` (swift-format, the formatter the toolchain ships since Swift 6), `lint --strict --recursive` over every Swift file; rules `NeverForceUnwrap`, `NeverUseForceTry`, `NeverUseImplicitlyUnwrappedOptionals` on | official, in the image, no extra download. SwiftLint is third party and is not used |
| Network port | `Transport` protocol; the real one is `URLSessionTransport` over `URLSession`, with `FoundationNetworking` on Linux | measured: `URLSession.data(for:)`, `URLSessionConfiguration.ephemeral`, `URLProtocol` stubs and `URLProtocol` stubs all work on Linux (a redirect through a `URLProtocol` does not: corelibs aborts with "doesn't currently handle redirects directly"), so the transport itself is tested, not only a fake |
| Deadline | a task-group race of the call against `Task.sleep`; the loser is cancelled | a `Transport` must honour cancellation (URLSession does): a call that ignores it holds the answer back. This is the difference from the web client, whose deadline is its own timer |
| JSON | `JSONDecoder` into a small `JSONValue`, then a hand-written strict schema | `Codable` ignores unknown keys; the contract is strict (an unknown key, a number for a string, a bad decimal or timestamp is a typed `schema` error carrying paths and codes, never values) |
| Money | decimal STRING end to end, formatted by digit arithmetic | no `Double`, no `Decimal`, no locale database: the same rule as the web `format` package (grammar, 128 chars) |
| Credentials | `TokenStore` port in `Core`; the Keychain adapter lives in `Xcode/` (`ThisDeviceOnly`, after first unlock). A Keychain item SURVIVES an uninstall of the app: a team that wants a fresh install to start signed out must keep a first-launch marker (a file in the app's container, NOT `UserDefaults`, which the module refuses) and clear the item when it is missing | `UserDefaults` is refused everywhere; nothing in the package names a storage API |
| Views | `RootView` + `AccountScreen` + `ButtonView`, input = a view-state, output = `intents.refresh()` | the rule "views read view-state and call intents" is in the guard AND the module check |
| App target | libraries `App`, `Presentation` and `Core` are products; the `@main` is the Xcode shell's | SwiftPM cannot build an iOS app; the shell imports `App`, `Presentation` and `Core`, and an app target links products only (a rule ties every non-system import under `Xcode/` to a declared product) |
| Device family | iPhone only (`UIDeviceFamily [1]`, portrait) | an iPad build needs its own orientation list and layouts and fails store validation with a portrait-only list; stated, not left implicit |
| Platforms | iOS 17, macOS 14 (so `swift build` of the views is possible on a Mac) | the views use no API newer than that |

### Availability audit (API against the declared minimum, iOS 17 / macOS 14)

A Linux build has no availability gate: an API newer than the declared minimum stays green here and is a compile error on a Mac. The code was
audited and the minimum KEPT at iOS 17 / macOS 14 (not raised). What the non-UI and view code uses, and since when: `Duration`, `ContinuousClock`,
`Task.sleep(for:)`, `Duration.components` (iOS 16); `withTaskGroup`, `Task`, `async` (back-deployed, iOS 13); `URLSession.data(for:)` (iOS 15);
typed throws and `do throws(...)` (a language feature of Swift 6, no OS gate); `AccessibilityNotification.Announcement` (iOS 17, the reason for the
floor); SwiftUI `foregroundStyle`, `task`, `ProgressView`, `accessibilityElement`, `ColorScheme` (iOS 15 or earlier). One use WAS above the minimum and is
fixed: `String(validating:as:)` (iOS 18 / macOS 15), replaced by `String(decoding:)` plus a round-trip comparison. The module check and the guard carry a deny
list of known post-minimum symbols (`String(validating:)`, `Synchronization`, `Mutex`, `Atomic`, `InlineArray`, `Span`, `MeshGradient`, `@Entry`,
`Observations`, `Task(name:)`, `isolated deinit`); a symbol that is not on it is NOT caught on Linux, which is why "availability errors" is the first item
of "Check on a Mac".

### Pins

```pins
swift 6.4.3
image swift:6.4.3-noble@sha256:2bc2056cd84d930f86b8a292858f7696b0e469e95d06cd74f4a542666dd32222
tools-version 6.2
language-mode 6
```

## The Linux gates

| Gate | Command (`apps/mobile-swift`) | What a failure means |
|---|---|---|
| lint | `make lint` = `swift format lint --strict --recursive Sources Tests Xcode Package.swift` | style or an `Never*` rule |
| build | `make build` = `swift build -Xswiftc -warnings-as-errors` | any warning or error in `Core`, `Data`, `DesignTokens`, `Presentation`, `App` (empty on Linux) |
| test | `make test` = `swift test -Xswiftc -warnings-as-errors` | a test, or the guard |

All through `gates/in-swift.sh`: image from `image.lock` (64-hex digest validated), sources mounted READ-ONLY at `/src`, a separate writable
`/build` (`.cache/swift` by default, git-ignored), `--network none`, `--cpus 2 --memory 6g --pids-limit 1024`, non-root, `--cap-drop ALL`,
`no-new-privileges`, no docker socket. The cidfile lives in a private `mktemp` directory no container mounts (the wrapper refuses a TMPDIR inside
the mounted unit); a container is removed only by the 64-hex id the runtime wrote there, never by name; TERM is forwarded and the exit code kept.

### The guard (`Tests/GuardTests`)

Rules over one file, run on source with comments and string contents blanked (`Lexer`, interpolation code kept): `secrets` (key shapes, PEM,
tokens, `key = "..."` assignments, plist keys), `http-endpoint`, `ats` (no `NSAppTransportSecurity` or any exception key; `ApiBaseURL` must be
https), `no-userdefaults`, `no-print` (the print family, `Logger`, `os_log`: nothing logs in shipped code), `no-force` (`!` after a name, `)`, `]`,
`}`, so `try!`, `as!`, implicitly unwrapped types, `fatalError`, `preconditionFailure`; it applies to ALL shipped code, not only the request path:
there is no safe subset to define), `no-dynamic-code` (`dlopen`, `NSClassFromString`, `Bundle.load`, JavaScript engines, `Process`), `layering`
(imports per target: `Core` none; `Data` Core + Foundation; `Presentation` Core, Data, DesignTokens; views `Presentation`, `DesignTokens`,
`SwiftUI`), `thin-views`, `no-raw-values`. Rules over the tree: `dependencies`, `privacy-manifest`, `a11y-identifiers`, `view-contract`, `intents`.
Every rule has a bad and a good fixture, and the live tree must produce no finding. Trust model: it guards against the mistakes of an ordinary
maintainer, not a deliberate evasion.

**Thin views, concretely.** An ALLOW list, not a ban list. In `Sources/App` a view may use `switch` over a plain path of names with `case .name:` arms,
`if let` / `if case`, `ForEach`, and assignment. The only names it may reach through `.` or call are the ones listed in
`Tests/GuardTests/AppAllowList.swift` (SwiftUI modifiers, Presentation view-state fields, tokens, the members of the two `ScreenModel` protocols);
a new name is a red build until a reviewed diff adds it. Refused: `guard for while repeat defer do try throw catch else where as is`, a plain `if`,
tuple patterns, every operator but `=`, `->` and optional chaining (so `==`, `??`, `!` in any position, a ternary `?` in any spacing), ranges, string
interpolation, numeric literals, raw colours, fixed font sizes, a `Task` closure holding anything but one `await intents.<intent>()`, any `#if` other
than `#if canImport(SwiftUI)` around the whole file. A view may name no theme: `Tokens.Light` / `Tokens.Dark` appear only in `Palette.swift`, and the
view maps the system colour scheme to `Appearance` in one place (`ColorScheme.appearance`). The only receivers a view may call are `intents` and
`model`, with members of the two protocols; the screen must draw a `case` for every `AccountViewState.Kind`. The rule is implemented TWICE, by
different methods: the Swift guard uses the allow-list of names plus an operator-run scan; the Python module check tokenises the file and requires
every `.name` to be declared by Presentation / DesignTokens, a local, or a short SwiftUI vocabulary. They enforce one rule in two places, so a bypass of
one method must also pass the other; each of six known bypasses (`where`, `??`, a tuple pattern, an unspaced ternary, `!`, a method that was not on a
ban list) is a bad fixture in both.

**Identifiers and rendering.** `.accessibilityIdentifier` appears once, in `A11y.swift`, applying `data.identifier` of a view-state `A11y`; every constant of
`AccessibilityID` must be named by a `PresentationTests` test; every field of the `A11y` data must be rendered by `A11y.swift` (`data.<field>`: a field
nothing renders is red); the live announcement is posted there and nowhere else, from `AccountViewMapper.announcement`, which Linux tests.

**Tokens.** `Tokens.swift` is generated: `mobile-swift-check.sh --print-tokens` renders it from `design-system/packages/tokens/src/json`, and the
check fails (rules `tokens` and `token-sync`) when any value or the file itself differs. 21 colours x 2 themes and 29 dimensions are vendored.
A generated repository has no copy of the design system source next to this unit that a container could read, so the equality is enforced HERE
(this repository's module check), not in the generated repository's CI: a team that changes the design system re-vendors with the command above.

**Duplicate keys.** The strict JSON parser detects a duplicate object key by Swift `String` equality, which treats canonically equivalent Unicode (`\u00e9` and `e` + `\u0301`) as the same key: stricter than most parsers, intended, and tested. Keys equal only after unescaping (`"a"` and `"\u0061"`) are duplicates too; an integer beyond `Int` is never wrapped (it becomes a double, which an integer field refuses with a typed issue).

**Wording and fixtures.** The error wording and the three recorded answers are COPIES of web-react's; the module check holds them equal.

## Dependencies

ZERO third-party packages: `dependencies: []`, no `Package.resolved` (there is nothing to pin), and the check and the guard each refuse the first
`.package(` and any lockfile. The slice needs Foundation and SwiftUI only. Adding one is a decision: exact versions (`.package(url:, exact:)`),
a committed `Package.resolved`, `swift package resolve --force-resolved-versions` in a step that alone gets `SWIFT_NETWORK=bridge`, and
`osv-scanner --lockfile=Package.resolved` (osv-scanner reads `Package.resolved`). There is no dependency audit to run today, and none is claimed.

## What a team gives up compared with the web templates

- A Mac and Xcode for everything that touches a view, a signature or a device (the macOS lane below).
- The browser tier (axe, overflow, console guard): nothing equivalent runs on Linux. The accessibility data is tested; its rendering is not.
- Property tests and a mutation baseline: this module has the selftest of its own check, not a registered mutation baseline.

## The macOS lane (documentation, not a workflow)

Opt-in, on a Mac with Xcode. Not run here, not a workflow, and the module check refuses a macOS runner in the shipped workflow.

```
cd apps/mobile-swift
# 1. type-check and unit-test everything, views included, on a Mac (the App target compiles for real there)
swift build -Xswiftc -warnings-as-errors && swift test
# 2. the views for the iOS SDK, no signing
xcodebuild build -scheme MobileSwift-Package -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
# 3. the tests on a simulator (needs a simulator runtime installed: xcrun simctl list runtimes)
xcodebuild test -scheme MobileSwift-Package -destination 'platform=iOS Simulator,name=iPhone 16'
```

Requirements (UNVERIFIED, not measured here): a Swift 6.2-or-newer toolchain for tools-version 6.2 (Xcode 26 ships Swift 6.2) and an iOS 17 SDK; the scheme name `MobileSwift-Package` and the simulator name `iPhone 16` are guesses to confirm with `xcodebuild -list` and `xcrun simctl list devices`.

An app project in Xcode adds the package as a local dependency, the `App` product, `Xcode/MobileSwiftApp.swift`, `Xcode/KeychainTokenStore.swift`,
`Config/Info.plist` and `Config/PrivacyInfo.xcprivacy`. A CI job for it, SKETCHED and not added to any workflow:

```
jobs:
  macos:
    runs-on: macos-15            # pin the image and Xcode (xcodes / setup-xcode by SHA) in the real job
    steps:
      - uses: actions/checkout@<sha>
      - run: cd apps/mobile-swift && swift build -Xswiftc -warnings-as-errors && swift test
      - run: cd apps/mobile-swift && xcodebuild build -scheme MobileSwift-Package -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO
```

## Not proven

Nothing below is proven by any gate of this module, and nothing above implies it:

- **The SwiftUI views compile.** `App` is an empty module on Linux: not parsed past `#if canImport(SwiftUI)`, not type-checked. A typo in a view is
  invisible to every Linux gate (only `swift format lint`, which parses syntax, and the text rules see the files). The `xcodebuild` lane above is how a team checks.
- **Runtime on a simulator or a device**: layout, Dynamic Type, dark mode, focus, the `.task` / `observe` binding, a real network.
- **Accessibility with VoiceOver**: the labels, values, traits and identifiers are tested as data; that SwiftUI renders them (`a11y()`), that the
  reading order is right and that the trait mapping behaves is not.
- **Code signing, provisioning, App Store packaging, review**: nothing here builds an `.ipa`. `Info.plist` and `PrivacyInfo.xcprivacy` are checked as
  text only: Xcode's validation of them is not run.
- **The Keychain adapter** (`Xcode/KeychainTokenStore.swift`): not compiled on Linux (no Security framework), not run anywhere.
- **The Xcode shell** (`@main`, the Info.plist lookup of `ApiBaseURL`).
- **Response size cap is applied after the body is buffered**: `URLSession.data(for:)` holds the whole answer before the client checks its length, so the cap protects the parser and the screen, not the memory of a hostile server's first megabytes; a streaming cap needs `URLSession.bytes`, which is not exercised here.
- **Redirect refusal** (what a team must check on a device or simulator: that a 3xx from the API surfaces as an `http` error with status 3xx and is never followed, because the delegate below is the only thing guaranteeing it) (`URLSessionTransport` installs a task delegate that answers a redirect with `nil`). A redirect cannot be simulated on Linux (swift-corelibs-foundation traps on it, measured), so the delegate is not exercised on any platform here.
- **TLS behaviour of a real server**, certificate pinning (none is configured), and the Apple platform's own ATS enforcement.
- **That the token source equality holds in a generated repository** (it is checked in this one; see Tokens).
- **x86_64 Linux**: the digest is a multi-architecture index and was measured on `aarch64` only; CI runs `x86_64`.
- **Apple platform statements not read from Apple**: the privacy manifest keys and the five required-reason categories, the ATS rule (no exception keys, https only), the Keychain class `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` and `ITSAppUsesNonExemptEncryption false` come from general knowledge, not from a page that could be read; verify them against Apple's current documentation before shipping.
- Mutation testing of the Swift code (no Swift mutation tool is registered in this repository).

### Check on a Mac

The first person with Xcode verifies these, each of which the Linux gates could only make likely or could not see:

0. **Availability errors first.** The first Mac build will show any API newer than iOS 17 / macOS 14 that the deny list does not know; fix each by lowering the use or raising the declared minimum (and this README).
1. **The package's library products** (`App`, `Presentation`, `Core`) are enough for the Xcode app target to import everything the shell imports, with explicit modules on.
2. **`.accessibilityElement(children: .contain)` on the screen root** keeps the children individually focusable and does not push the screen's label or identifier down to them (VoiceOver and the accessibility inspector).
3. **The model is built once**: the `@main` struct builds it in `init`; confirm the root keeps observing the same model across scene changes.
4. **Info.plist**: `CFBundleExecutable`, `CFBundlePackageType`, `CFBundleName` and `UIDeviceFamily [1]` are accepted by the project (or set `GENERATE_INFOPLIST_FILE` and move the keys to build settings), and a scene manifest is not needed by the SwiftUI lifecycle.
5. **The Button action isolation**: `ButtonView.action` is `@MainActor () -> Void` passed to `Button(action:)`; confirm it compiles without a concurrency diagnostic in Swift 6 mode.
6. **The delegate's Sendable near-miss**: `NoRedirects` (an `NSObject` task delegate) is handed to `URLSession`; confirm Swift 6 mode accepts it without a Sendable warning on Apple's Foundation (Linux accepted it), and that a real 3xx is surfaced as an `http` error, not followed.
7. **Dark mode**: switch the simulator appearance; text, page and button colours follow `Theme.palette(.dark)` (the values and the contrast are tested on Linux, the environment mapping is not).
8. **The live announcement**: whether `AccessibilityNotification` needs `import Accessibility` in `A11y.swift` (if the compiler cannot find it, add that import: the layering rule allows exactly that system import in that one file); then `AccessibilityNotification.Announcement` is spoken for loading, an error and a loaded account, once per change.
9. **The Keychain adapter**: update-then-add, `errSecInteractionNotAllowed` before the first unlock gives the "device is locked" error and not a sign-out, and a Keychain item surviving an uninstall behaves as the first-launch note above says.

## Sources

Read for this module (2026-12-08): swift.org install page (latest stable 6.4.3), Docker Hub official `swift` repository (tags `6.4.3-noble`, `6.4-noble`),
the swift-format README (the formatter ships in the toolchain from Swift 6; `lint --strict --recursive`). Apple's "Describing use of required reason
API" page returned only its title to the fetch tool (nothing from Apple was read): the privacy manifest keys (`NSPrivacyTracking`, `NSPrivacyTrackingDomains`,
`NSPrivacyCollectedDataTypes`, `NSPrivacyAccessedAPITypes` with `NSPrivacyAccessedAPIType` and `NSPrivacyAccessedAPITypeReasons`) and the five categories
are from general knowledge of that documentation and are checked here only for internal consistency, NOT against Apple's current page. ATS (no
exception keys, https only), the Keychain data protection class (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and `ITSAppUsesNonExemptEncryption`
likewise follow Apple's documented guidance as the author knows it and were not re-read.
