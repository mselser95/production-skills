# mobile-flutter

The Flutter alternative for the mobile client: ONE application, `apps/mobile-flutter` (unit `mobile-flutter`, `kind: app`, `language: dart`), the same
account view as the web apps (loading, empty, error, ready, and one action, Refresh, plus a retry), over the SAME service API contract (mirrored in
Dart, not imported) and styled from the SAME design-system tokens (vendored, held equal to the source by the module check).

**This module is an alternative, not a default.** Nothing in the monorepo root or the architect cards makes Flutter the default mobile stack, and this README
describes this module only.

## Use

- `requires`: `monorepo-root`. The design system and web-react are READ by this module's check (the token source, the Button's variants, the API
  contract and the recorded fixtures) in THIS repository; an assembled repository does not need them, because the Dart app copies what it uses.
- No slot. The unit is `apps/mobile-flutter`; the module's one root file is `.github/workflows/mobile-flutter.yml` (read-only permissions, actions pinned by
  SHA, NO schedule: the check refuses one).
- CI is ONE job: it loads the toolchain image from a cache keyed by the hash of `image.lock` and the Dockerfile (on a miss it builds the image, about 2 to 8 minutes, and the cache action saves it), then runs deps, check-fast, build and audit. A cold run pays the image build; a warm run is expected at about 4 minutes (an estimate, not a CI measurement).
- In the assembled repository, from `apps/mobile-flutter` (every gate runs in a container; the host needs Docker and nothing else):
  `make image` (once: builds the toolchain image), `make deps` (`pub get --enforce-lockfile`, the one step with network), `make check-fast` (format,
  analyze, tests, the tools' red controls), `make guard`, `make build` (release web build, size budget, secret scan), `make audit` (needs the advisory
  database). Each gate runs under `timeout 110`.
- The root does not run a `dart` unit yet: `dart` is a new language. The registration list at the end says what the root must learn.

## What was built

| Step | What runs | Container flags | Network |
|---|---|---|---|
| image | `docker build` of `image/Dockerfile` from `image.lock` | one build, once | yes (the archive, the base image, `flutter precache --web`) |
| `deps` | `flutter pub get --enforce-lockfile` | `--cpus 2 --memory 6g --pids-limit 1024`, non-root, `--cap-drop ALL`, no-new-privileges, sources `:ro` | yes |
| `format` | `dart format --set-exit-if-changed` | same | none |
| `analyze` | `flutter analyze --fatal-infos --fatal-warnings` (strict-casts, strict-inference, strict-raw-types, recommended lints plus rules as errors) | same | none |
| `test` | `flutter test --machine` piped into `tool/test_report.dart` (zero tests, a skip, a failure or an error is red) | same | none |
| `guard` | `test/guard_test.dart`: each rule on a bad and a good fixture, then the real source | same | none |
| `build` | `flutter build web --release --no-web-resources-cdn` then `tool/bundle_check.dart` (gzip budget per class, secret scan of the bundle) | same | none |
| `audit` | osv-scanner over `pubspec.lock`, plus its red control (a lock holding a package with a known advisory) | `--cpus 1 --memory 1g` | yes (api.osv.dev) |

**What the build is, honestly.** `flutter build web` is NOT the mobile artefact. It is what can be built in a Linux container without privileges and without
the Android SDK: it proves the release compiler (dart2js) accepts the code, that tree-shaking keeps the bundle small, and that no secret-looking value is
compiled in. The mobile artefacts, `flutter build apk` and `flutter build ios`, were NOT built: the APK needs the Android SDK, a JDK and the Android SDK
licences to be accepted, none of which is in the toolchain image (the image refuses to install them: a check rule), and its Gradle build downloads from
Maven at build time, which breaks "network only for `pub get`". iOS needs macOS and Xcode. The `release-apk` Makefile target shows the command (with
`--obfuscate --split-debug-info`) and is run by no gate.

### Measured (2026-12-08, one arm64 laptop, the amd64 image emulated, `--cpus 2 --memory 6g`, host load average above 100 from other jobs)

| Gate | Wall time (s) | Result | Red control |
|---|---|---|---|
| `format` | 4 | clean | a mutation of any file the formatter changes (the check pins `--set-exit-if-changed`) |
| `analyze` | 11 | No issues found | every rule of `analysis_options.yaml` is pinned by the check; the first run found 10 issues and each was fixed |
| `test` | 16-33 | 190 passed, 0 skipped | `tool/test_report.dart --self-check` (zero tests, a skip, a failure, an error, no final result: each judged red) |
| `guard` | 11-39 | 84 passed (each rule bad and good, each known bypass, then the real source) | one fixture per rule; a rule that stops matching fails its bad fixture |
| `selftest-tools` | 9 | ok | the two tools judge planted bad inputs red |
| `build` | 36-44 | main.dart.js 498233 B gzip (budget 550000), engine 13203295 B (14500000; WEB ONLY, on disk: every CanvasKit variant gzipped on disk, not a download size and not an app size), rest 264358 B (290000) | budget 1000 for `mainJsGzip` went red with the over-budget line; the planted access key is found by the self-check |
| `audit` | 2 each | no advisory in `pubspec.lock` (39 packages) | `--control`: archive 3.3.7 reports GHSA-9v85-q87q-g4vg; offline the scanner exits 127 and the gate exits 2, never clean |

Headroom is about 10% on each class (550000 / 498048 = 1.10). The `engine` class is CanvasKit and its glue (web only, on disk), which is the engine and not the app; it is budgeted so a
change of renderer is seen. Every gate was under 110 s in the first run. In the review round, with the host still loaded (load average 70-100), `analyze` took 30 s and `build` took 111 s on one run (killed by `timeout 110`: a FINDING, not retried as a gate) and 188 s on a measurement run with a longer limit; the earlier 36-44 s were measured on a less contended host. On the shared laptop the build gate is therefore NOT reliably under two minutes; on a Linux x86-64 runner it is expected to be (not measured). The image build took 8-10 minutes under that load: a cache miss in CI, not a gate.

## Decisions (versions checked on 2026-12-08, all at least 7 days old)

| Question | Choice | Why |
|---|---|---|
| Flutter and Dart | Flutter 3.50.1 (2026-11-20), Dart 3.14.0 | the latest stable at least 7 days old (3.50.2, 2026-12-05, is three days old); source: Google's release manifest, `releases_linux.json` |
| Toolchain image | REBUILT from Google's release archive on `debian:13-slim` pinned by digest; the archive pinned by the sha256 the release manifest records (`docker build` verifies it with `ADD --checksum`) | there is no upstream-official Flutter image. The community image (`cirruslabs/flutter`) stopped at Flutter 3.44.0 (2026-05) and its repository says updates end in 2026, so pinning it by digest would pin an old SDK. The trust decision, stated: Debian's signed archive (packages not version-pinned), Google's archive (hash-pinned). A locally built image has no registry digest: its identity is the label `dev.flutter.archive.sha256`, checked by the wrapper before every run |
| Platform | `linux/amd64` | Google ships the Linux SDK for x86-64 only. On an arm64 host the image runs emulated: slower, same results (the timings below say which host) |
| UI toolkit | `package:flutter/widgets.dart` over `WidgetsApp`, no Material, no Cupertino | the design system IS the look; Material would bring its own colours and sizes. `uses-material-design: false` |
| HTTP | `package:http` 1.6.0 with `AbortableRequest` | the one runtime dependency besides the SDK; `dart:io`'s client does not compile for web, and the abort trigger gives real cancellation. The client is injected, so tests use a fake |
| State | a `ChangeNotifier` controller (`RemoteController`) and a sealed `Remote<T>` | the slice has one screen; a state-management package is a decision (deny list), not a default |
| Navigation, storage, plugins | none | one fixed screen; credentials go through a `SecureTokenStore` PORT (the slice sends none); no plugin with native code (deny list) |
| Lock file | `pubspec.lock` committed, `flutter pub get --enforce-lockfile` everywhere | exact versions in `pubspec.yaml`, hashes in the lock, hosted on pub.dev only (check rule) |
| Dependency audit | osv-scanner v2.7.1 (published 2026-11-09), image pinned by digest, over `pubspec.lock` | osv-scanner supports `pubspec.lock`; `audit.sh --control` scans a lock holding a package with a published advisory and must see it |
| Supply chain of the image | `apt` reads a dated Debian snapshot over https, whose `InRelease` is pinned (`DEBIAN_INRELEASE_SHA256`); everything `flutter precache` downloads is checked against `PRECACHE_TREE_SHA256` (`image/precache-verify.sh`) | a rebuild installs the same packages and artefacts, or fails |
| Telemetry | `flutter config --no-analytics`, `dart --disable-analytics` in the image, and `FLUTTER_SUPPRESS_ANALYTICS`, `DART_SUPPRESS_ANALYTICS`, `CI` in every run, network off | nothing phones home in a gate. Stated plainly: the analytics opt-out relies on the environment variables of each run, because the image's `flutter config` state is written to the build user's home and the per-run HOME is `/work/home` (a fresh directory) |
| Golden tests | NOT used | a golden compares pixels, and text rendering is not deterministic across hosts and font stacks (the image has no pinned fonts); a flaky golden is worse than none. Layout is proven by sizes and semantics instead |
| Error boundary | `FlutterError.onError`, `PlatformDispatcher.onError`, `ErrorWidget.builder` -> one fixed message; no stack printed in release | nothing of the error is shown or logged, because it can hold anything. The price: no crash reporting at all (a team adds one on purpose) |
| Budget | gzip bytes per class of `build/web` against `budget.json`, measured with headroom (see the table) | the same idea as the web apps' budget |

Sources: [Flutter release archive](https://docs.flutter.dev/install/archive), the release manifest
(https://storage.googleapis.com/flutter_infra_release/releases/releases_linux.json), [pub get](https://dart.dev/tools/pub/cmd/pub-get) (`--enforce-lockfile`),
[pub lockfiles](https://dart.dev/tools/pub/private-files), [Dart analysis options](https://dart.dev/tools/analysis), [Flutter testing](https://docs.flutter.dev/testing/overview),
[integration tests](https://docs.flutter.dev/testing/integration-tests), [error handling](https://docs.flutter.dev/testing/errors), [security](https://docs.flutter.dev/security),
[obfuscation](https://docs.flutter.dev/deployment/obfuscate), [accessibility](https://docs.flutter.dev/ui/accessibility), [Flutter CLI](https://docs.flutter.dev/reference/flutter-cli),
[osv-scanner lockfiles](https://google.github.io/osv-scanner/supported-languages-and-lockfiles/).

## Tokens: one source, a vendored file, an equality check

The design system's tokens are JSON (`design-system/packages/tokens/src/json/*.json`). Dart cannot import them and the design system is not edited. Instead
`apps/mobile-flutter/lib/tokens/tokens.dart` is GENERATED from that source by `scripts/mobile-flutter-check.sh --emit-tokens` (it resolves the aliases the
same way: rem x 16 becomes logical pixels, `#rrggbbaa` becomes `0xAARRGGBB`), and the module check resolves the source AGAIN and compares: every colour of both
themes, spacing, radii, border widths, control heights, font sizes, weights, line heights and durations. A drifted value, a missing token and an extra token are
each red (`tokens`); `lib/ui/palette.dart` must assign every colour of both themes (`palette`). The font family stack of the design system is a CSS stack and has
no Flutter counterpart: the platform font is used. The named typography styles are composed by hand from the size, weight and line-height tokens
(`lib/ui/text.dart`) and that composition is not compared.

Everything else reads these names. A raw `Color(0x...)` or a number where a token exists (spacing, radius, size, border width, font size) is refused twice: by
the guard test (`raw-colour`, `magic-number`) and by the module check (`raw-colour`, `magic-number`).

### Parity table (the Dart `Button` against the design-system `Button`)

| Aspect | Design-system `Button` (React / CSS) | Dart `Button` (`lib/ui/button.dart`) | Proven by |
|---|---|---|---|
| Element | native `<button type="button">` | `Semantics(button: true)` over a focusable, tappable box | `button_test.dart` (semantics) |
| Variants | `primary`, `secondary`, `destructive` | the same list (the check compares it with the design system's) | `button_test.dart`, check `button-parity` |
| Sizes | `sm`, `md`, `lg`, `xl` by `controlHeight` | the same, height at least the token | `button_test.dart` (3 variants x 4 sizes) |
| Colours | `color.action.<variant>.default/hover/pressed`, disabled tokens | the same roles from `Palette` (hover and press tracked); both themes | `button_test.dart` (light, dark, disabled) |
| Loading | `aria-busy`, `aria-disabled`, focusable, `onClick` not called | disabled in the semantics tree, hint `Loading`, focusable, `onPressed` not called by a tap or a key | `button_test.dart` |
| Loading, whatever the caller passes | the component's value wins (the bug found in the Vue port) | the same: the semantics are computed from `loading`, never from a caller flag; a test passes a callback AND one passes none | `button_test.dart` (both cases) |
| Busy flag | `aria-busy` | NOT the same: Flutter's semantics tree has no busy flag; busy is `enabled: false` plus the hint | by construction; no screen-reader run |
| Disabled (no handler) | `disabled`: not focusable | `onPressed == null`: not focusable, disabled colours, no tap | `button_test.dart` |
| Spinner placement | beside the label, over the leading icon, or over the trailing icon when it is the only content; size does not change | the same three cases; sizes compared before and after | `button_test.dart` |
| Icons | `leadingIcon` / `trailingIcon`, decorative | the same, wrapped in `ExcludeSemantics`; the name comes from the label | `button_test.dart` |
| Empty content | renders no label and no icon | `label: ''` renders no `Text` | `button_test.dart` |
| Keyboard | Enter and Space | Enter and Space through `ActivateIntent` | `button_test.dart` |
| Reduced motion | the spinner stops | the spinner stops when `MediaQuery.disableAnimations` is set | `button_test.dart` |
| Focus ring | outline `borderWidth.medium`, offset | a ring of the same token width around the box | not compared pixel by pixel |
| Touch target | n/a (pointer) | the touch area is at least 48 x 48 logical pixels (`minTapTarget`, a PLATFORM minimum kept in `lib/ui/platform_metrics.dart`, not a design token: the one number the raw-metric rule allows outside the tokens); the drawn box keeps its token height | `button_test.dart`: `meetsGuideline(androidTapTargetGuideline)` and `iOSTapTargetGuideline` for each size, an icon-only button, a tap in the padding |
| Other attributes | every native attribute passes through | NOT the same: only the listed parameters exist | by design |

## The data layer: the same contract as the shared `api-client`

`lib/data/api_client.dart` mirrors `web-react/packages/api-client`: the same five error kinds (`schema`, `http`, `network`, `body`, `request`), the same
reasons, the same `describeError` table, the same strict account schema (an unknown key is an error; the amount is a decimal STRING; the decimal pattern, the
128-character limit and the currency pattern are the web client's, and the module check compares them with it), the same 10 s default timeout, and no error
that carries a value read from a body or a header. Differences stated: the body is bounded (1 MiB; a larger one is a `readFailed` body error), cancellation
is `AbortableRequest.abortTrigger` plus a race against the deadline (so a client that ignores the trigger still ends on time), and only
`GET /accounts/{accountId}` is implemented (the other endpoints add a function, a validator and a fixture each). The recorded fixtures `account-get.200/404/502`
are copied into `test/fixtures` and held byte-equal (as JSON) to web-react's by the check (`fixtures-sync`).

Money is formatted without ICU and without a binary float (`lib/format/money.dart`: grouped by thousands, the fraction kept as given, the currency code after
it), so the Dart screen shows `1,234,567.8900 EUR` where the web shows `EUR 1,234,567.89` with a symbol. A team that needs locale-aware money adds a formatting
package on purpose.

## Security, as gates

| Policy | Gate |
|---|---|
| No secret in the app: configuration only through `--dart-define` names on an allowlist (`API_BASE_URL`), read only in `lib/main.dart` | guard `define-names`, `secret-name`, `hardcoded-secret`; check `no-secret-define`; the bundle is scanned for key shapes (`tool/bundle_check.dart`) |
| No `dart:mirrors`, no `dart:ffi`, no deferred or spawned code | guard `no-dynamic-code`; check |
| https only: no `http://` literal, `usesCleartextTraffic="false"`, no ATS key in `Info.plist`; `http` for loopback only in a debug build (`readConfig`) | guard `cleartext`; check `platform-manifests`; `config_test.dart` |
| No WebView, no `dart:html` | guard `no-webview`; deny list |
| No credential in plain storage: a `SecureTokenStore` port, no `shared_preferences`, `hive`, `sqflite`, `path_provider` | guard `plain-storage`; deny list (a transitive dependency counts: the lock is read too) |
| Logs without PII: one file prints, in debug only, and only an enum name | guard `print`, `log-argument`, `error-in-text` |
| One place builds the HTTP client; no platform channel, no process, no native view | guard `http-boundary`, `platform-channel` |
| Permissions: INTERNET only, backups off; the activity keeps Flutter's own `configChanges` | guard `permissions`; check `platform-manifests`, `config-changes` |
| Dependencies: exact versions, lock enforced, hosted on pub.dev with hashes, deny list, audit | check `manifest`, `deny-list`, `lockfile`; `make audit` |
| Release builds obfuscated, debug info kept out of the repository | the `release-apk` command (not run by a gate); check `platform-manifests` reads it |

## Layers

`lib/tokens`, `lib/format`, `lib/data` (no UI), `lib/ui` (primitives; imports tokens only: never data), `lib/shared` (composition over ui and data), `lib/features/<name>`
(a feature never imports another), and the app root. The rule is enforced by the guard test (`import-boundary`, with a fixture per forbidden edge) and by the module check
(`layers`), so a team that deletes one still has the other.

## Pins

```pins
dart 3.14.0
flutter 3.50.1
flutter_lints 6.0.0
http 1.6.0
```

## Platform folders: what ships and why

Only the files that carry SECURITY AND LIFECYCLE POLICY ship, because the guard and the check read them: `android/app/src/main/AndroidManifest.xml` (INTERNET only,
cleartext off, backups off, and Flutter's own activity attributes, `configChanges` included: without them Android restarts the activity on rotation, font-scale and
dark-mode changes and drops all app state), `android/app/src/debug/` (see below) and `ios/Runner/Info.plist`. The rest of an Android or iOS project (Gradle files, the
Xcode project, icons, themes, the launcher activity class) is generated, because it is large, version-bound code that this repository cannot build or verify.

**What `flutter create` does to this unit (RUN, offline, in the toolchain image, on a copy of the template).** `flutter create --no-pub --platforms android,ios
--project-name mobile_flutter .` skips existing files: the shipped `AndroidManifest.xml`, the debug overlay and `Info.plist` came out byte-identical, and
`pubspec.lock` and `pubspec.yaml` were untouched. It ADDED 73 files under `android/` and `ios/`, plus `.metadata`, `README.md`, `.idea/`, an `.iml`, and
`test/widget_test.dart`. That last file is the counter-app sample: it imports a package that is not a dependency and names a class that does not exist, so `flutter
analyze` and `flutter test` both FAIL on it (4 analyzer issues, 1 failed test, measured). The adopting repository must therefore run, in `apps/mobile-flutter`:
`flutter create --platforms android,ios --project-name mobile_flutter --org <your.org> .`, then `rm test/widget_test.dart README.md`, then `git diff` (the three policy files
must show no change) and `make check-fast`. It also tried to add `exclude: build/**, android/**, ios/**` to `analysis_options.yaml`; those three lines are shipped already,
and the check allows exactly them. `.metadata` is committed; the build outputs are not. Not run here: the generated Gradle build itself (no Android SDK).

**Local development against an `http://` API (Android emulator).** The main manifest keeps `usesCleartextTraffic="false"`. Gradle merges `src/debug/` only into DEBUG builds, so
`android/app/src/debug/AndroidManifest.xml` adds `android:networkSecurityConfig` and `res/xml/network_security_config_debug.xml` allows cleartext for exactly `10.0.2.2` (the
emulator's alias for the host's loopback), with no base config. A release build has no network security config at all. The check and the guard prove it: cleartext in any other
source set, any other host, or a base config is red. A developer runs `flutter run --dart-define=API_BASE_URL=http://10.0.2.2:8080`; `readConfig` accepts `http` for loopback and
`10.0.2.2` only in a debug build (`!kReleaseMode`). This was reasoned from the manifest-merger rules and the config files, NOT run (no emulator): that debug builds merge
`src/debug` and that a network security config overrides `usesCleartextTraffic` on API 24 and later is documented Android behaviour, not something observed here. An iOS simulator
reaches the host as `localhost`, which App Transport Security does not allow over http either: use https locally (a development certificate) or add a debug-only ATS exception
in the adopting repository, which this unit does not ship.

## What a team gives up compared with the web templates

- A new toolchain (Dart, Flutter) and a toolchain image of 2 GB to build and cache; the gates are slower than the web apps' on an emulated host.
- The design system's components are ported by hand (only `Button` exists), and their parity is the team's to prove.
- Accessibility is Flutter's semantics tree, not the DOM: no busy flag, no landmarks; the assistive technology is not run here.
- A web bundle is the only artefact built here; the mobile artefacts need the Android SDK and macOS.

## Check on a device

Nothing below was run (no device or emulator). Each is a short manual check before a first release:

- First frame and the activity theme: the activity sets `android:theme="@android:style/Theme.Light.NoTitleBar"` (the parent of Flutter's own launch theme, so no generated resource is needed). Without a theme the platform default
  draws an action bar with the app label above the Flutter UI. Expected: no title bar. In DARK mode the window behind the first frame is the LIGHT theme's: a white flash before the first Flutter frame. A dark
  first frame needs a `values-night` resource (a generated or hand-written resource, which this unit does not ship) or Flutter's own `LaunchTheme`/`NormalTheme` from `flutter create`; check how it looks and decide.
- Rotation, font-scale and dark-mode changes keep the app state (`configChanges`).
- Dark-mode first window: once the `res` folder exists (after `flutter create`), add the pair `res/values/styles.xml` with a no-title light theme and `res/values-night/styles.xml` with a no-title dark theme
  (for example `Theme.DeviceDefault.NoActionBar` parents, or Flutter's own `LaunchTheme` and `NormalTheme` from the generated project), point the activity's `android:theme` at it, and check that the first window
  is dark in dark mode. Until then the first window is the light platform theme in dark mode (a white flash before the first Flutter frame).
- The debug overlay reaches `http://10.0.2.2:<port>` in a debug build and a release build refuses it.
- TalkBack and VoiceOver read the Refresh button as disabled with the hint "Loading" while it loads.

## Not proven

- no device or emulator run: no emulator (it needs KVM or a privileged container, which the rules forbid), no physical device. The `integration_test` flows
  are written, compiled and analysed by the gates and NEVER executed.
- no Android build (`flutter build apk` needs the Android SDK, a JDK, the Android licences and Maven access) and no iOS build (no macOS): no APK size is
  measured, and the budget is for the WEB bundle only.
- no store packaging, signing or release channel.
- no screen-reader run (TalkBack, VoiceOver): semantics are asserted on the semantics tree only.
- The platform-folder policy files are checked as text; a generated project may still change them, and the generated Gradle and Xcode files were never seen.
- `make audit` was clean on the date it ran, for the then-current advisories, and needs the network; no CI job runs it on a clock (the unit has no schedule).
- Timings were measured on one arm64 laptop running the amd64 image emulated, under load from other jobs; a Linux x86-64 runner is expected to be faster, which is a
  guess and not a measurement.
- The guard is text recognition, not analysis: a string built from pieces can name a forbidden API, and the analyzer (strict, zero issues) is the other layer.
- `ErrorWidget.builder` and the `FlutterError.onError` hook are proven with the framework's test binding, not with a crash on a device.
- Obfuscated secrets are out of the rules' reach: a value split into literals, rebuilt from parts, read from a file or a platform channel is not seen by the text rules (they refuse only the cheap spellings: `String.fromCharCodes`, `base64Decode`, a baked `defaultValue`). The analyzer and the bundle scan are the other layers, and neither finds a secret that is not shaped like one.
- The toolchain image is rebuilt, not pulled, and a rebuilt image is not bit-for-bit the same image, so no image id can be pinned: a cached image (CI) is **trusted by its key and label only**: the key is the hash of `image.lock` and the Dockerfile, and the wrapper checks the label's archive hash. Whoever can write that cache entry can replace the toolchain; a tar that fails to load is deleted and the image rebuilt in the same run, and the cache entry then stays as it was until the key changes.
- The base image is pinned by digest. Packages come from a dated Debian snapshot over https, and the snapshot's `InRelease` is pinned by sha256 and checked after every `apt-get update` (the very first update runs with TLS verification off because the slim base has no CA bundle: it carries no trust, since its index is checked against the pin before anything is installed). `Check-Valid-Until` is off only because a dated snapshot is past its validity window; the pin is what makes that safe. Debian's archive keyring still verifies the signed index and packages.
- Everything the Flutter tool writes on first use (`flutter config`, `dart --disable-analytics`, `flutter precache --web`, `flutter --version`) is verified by one digest (`PRECACHE_TREE_SHA256`, `image/precache-verify.sh`), wherever it is written: a snapshot of the whole of `/opt/flutter` and the build user's HOME before and after (mode, sha256, path; symlinks as target text; no timestamps), plus a `find / -xdev -newer <marker>` over the whole filesystem whose every file must be in the delta or the expected set. Anything outside the expected set, and ANY removal, fails the build. The step runs with **no network** (`RUN --network=none`), so nothing can be downloaded, and the digest has NO exclusion of any file or line: every file is hashed whole (the module check keeps the three lines that build the digest input exact and refuses any filter beyond the enumerated ones). History, measured: run with network, `flutter precache` made the tool `pub get` its own dependencies from pub.dev, which wrote about 100 `~/.pub-cache/hosted/pub.dev/.cache/<package>-versions.json` listings (the pub.dev API's version data, a different set each run, which is why they used to be left out of the digest); run offline as it was, the same command retried for 43 minutes and failed ("Failed to update packages"). The fix: install the dependencies from the package archives that ship inside the hash-pinned Flutter archive (`dart pub cache preload /opt/flutter/.pub-preload-cache/*.tar.gz`) and resolve with `dart pub ... get --offline` BEFORE the tool asks, so it finds its package config current and never opens a connection (the step takes 30-50 s). Result: 27441 files written, 0 removed, no listings, digest `90c9a6c8...`, identical in three from-scratch runs of that layer (forced with a cache-busting argument); the later gates (analyze, test, build) were run offline against the resulting image and pass. An earlier version stripped one `"generated": "<time>"` line from `.dart_tool/package_config.json`; measured on the pinned SDK, none of the three `package_config.json` files (`/opt/flutter/.dart_tool`, `/opt/flutter/packages/flutter_tools/.dart_tool`, one test fixture) holds that key, so the filter never removed anything and is gone: if a future SDK writes a timestamp, two from-scratch builds differ and the proof fails, which is the signal. `lockfile`, `engine.realm` and the stamps are touched without a content change and are allowed by name. Red controls on the built image: a wrong digest, a file written outside the expected set (HOME, `/opt/flutter`, `/var/tmp`) and a deleted file each fail the build.
- Build requirements: BuildKit (Docker 23 or later enables it; tested with Docker 29.3.1 and buildx 0.32.1). `RUN --network=none` and `ADD --checksum` need the Dockerfile frontend 1.6 or later, which BuildKit pulls by the digest on the first line of the Dockerfile (`# syntax=docker/dockerfile:1@sha256:...`: pinned, so the frontend is not a moving dependency). `--network=none` is a RUN option that BuildKit's executor enforces (the step runs in a sandbox with no network interface); it is documented in the Dockerfile reference (`RUN --network`), needs nothing from the host beyond BuildKit, and so applies on GitHub's `ubuntu-latest` runners, whose Docker builds with BuildKit. NOT checked on a runner here; the check I did run: the same step with the flag, locally, and a direct `docker run --network none` of the script.
- The CI image cache: one cache entry is a 1-2 GB tar, and GitHub's per-repository cache quota (10 GB) evicts the least recently used entries when it is exceeded, so each saved entry can push out other caches (the pnpm and pub caches of other jobs). Entries are saved only after a rebuild (a miss or a tar that fails to load), never on a hit, so the cost is one entry per change of `image.lock` or the Dockerfile, plus one per bad entry replaced.

## Registration (what a later pass must touch; this module edits none of it)

- `monorepo-root/scripts/monorepo_check.py`: a new language `dart` for kind `app` (`KINDS`); a `dart` unit is NOT a TypeScript unit, so the TS-only checks
  (`TS_STEPS`, the `typecheck` and `test` script grammar, the pnpm workspace entry) must skip it, and `units` must emit its steps as `make -C <path> check-fast`
  (CI) and `verify`; the settings check must accept a unit whose gates are a Makefile and a container wrapper.
- `monorepo-root` CI matrix and README: the dart unit runs the module's workflow (`mobile-flutter.yml`, `workflow_call`) or `make -C apps/mobile-flutter verify`;
  the README names the language, and says the mobile stacks are alternatives with no default.
- `scripts/tests/monorepo-assembly-selftest.sh`: `mobile-flutter` in the per-module loops, an assembly case with `--module monorepo-root --module mobile-flutter`
  (no slot), the refusal without `monorepo-root`, and a check that the workflow lands at `.github/workflows/mobile-flutter.yml` once.
- `scripts/tests/monorepo-root-ci-selftest.sh` (the root's CI matrix: a dart unit row), `scripts/tests/registration-parity-selftest.sh`, `_shared/probes/probe-wiring.sh` (EXCEPT row for `mobile-flutter-check.sh`), `benchmarks/suite-inputs.tsv` and
  `benchmarks/selftest-weights.tsv` (rows for `mobile-flutter-selftest.sh`), the architect cards (`ui-rendering-model-choice`: a mobile alternative that draws its
  own widgets, `tools: mobile-flutter`, backed by "Parity table" and "UI toolkit" above).
