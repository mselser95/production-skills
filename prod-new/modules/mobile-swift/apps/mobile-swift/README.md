# mobile-swift (`apps/mobile-swift`)

The native iOS account screen: Swift 6.4.3, Swift 6 language mode, SwiftPM, SwiftUI for the views, zero third-party packages. The module README
(`prod-new/modules/mobile-swift/README.md`, not placed into a repository) holds the decisions, the pins and the research; this file is what a
developer of the unit needs.

## Daily commands

```
make gates      # lint + build + test, in the official Swift image pinned by digest, no network (needs docker only)
make lint       # swift format lint --strict --recursive over every Swift file
make build      # swift build, warnings are errors
make test       # swift test: Core, Data (incl. the real URLSession over a stub), Presentation, DesignTokens, GuardTests
```

`SWIFT_BUILD_DIR=/some/dir make test` moves the writable build directory (default `.cache/swift`, git-ignored). The sources are mounted read-only.

## Where things go

- A rule of the domain: `Sources/Core` (imports nothing) with a test in `Tests/CoreTests`.
- A call to the backend: `Sources/Data` (a schema, a fixture in `Tests/DataTests/Fixtures.swift` copied from the web fixtures, a test).
- What the screen shows: `Sources/Presentation` (a view-state with its `A11y` data and an `AccessibilityID` constant that a test names).
- A view: `Sources/App`, inside `#if canImport(SwiftUI)`, reading a view-state and calling `intents`. No logic: the guard refuses it.
- A colour or a metric: `Sources/DesignTokens/Tokens.swift` is GENERATED from the design system; never edit it by hand.

## Not proven (the short list; the module README has it in full)

The SwiftUI views are not compiled or type-checked by any Linux gate; nothing runs on a simulator or a device; VoiceOver is not exercised (labels,
traits and identifiers are tested as data only); no code signing, no App Store packaging; the Keychain adapter and the Xcode shell are not built.
On a Mac, `xcodebuild build -scheme MobileSwift-Package -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO` is the first check of the views.
