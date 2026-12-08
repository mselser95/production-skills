# mobile-react-native

The first mobile module: a React Native application template (Expo SDK 58, managed workflow, TypeScript strict). ONE application, `apps/mobile` (unit `mobile`,
`kind: app`, `language: ts`), the same account screen as `apps/web` and `apps/web-vue` (loading, ready, error, and the empty state written out, a Refresh action, a retry,
a start-up error screen, one fixed crash message), over the SAME two framework-free packages (`@<SCOPE>/format`, `@<SCOPE>/api-client`, from web-react) and the
design system's tokens, so the three clients are comparable.

**The default frontend of a new repository is still React (`web-react`).** This module is what a team adds when the product needs a native client; it replaces
no web app, and nothing in the monorepo root, the architect cards or the demo changed their default.

## Use

- `requires`: `monorepo-root`, `design-system` AND `web-react`. The third is a cost, stated plainly (as for web-vue): `format` and `api-client` live in web-react, so
  assembling the mobile app also assembles web-react's React app. The unit ids differ (`web`, `web-vue`, `mobile`), so the apps coexist in one repository.
- One slot, `SCOPE`, the same slot the siblings declare; give it once. The package is `@<SCOPE>/mobile`.
- No new unit kind and no root rule change: the unit is a TypeScript `app` with `typecheck` and `test` scripts, which is all the root's discovery asks of one
  (`make check-fast` = `tsc`, `make test` = `pnpm run test`). It has NO `e2e` script on purpose: in the root, `e2e` means a browser tier with a runner image; the device lane is
  opt in and its flows are parsed, not run, by `test` (below). The module adds no workflow, no schedule and no root file.
- In the assembled repository: `make lock`, `pnpm install --frozen-lockfile --ignore-scripts`, then in `apps/mobile`: `pnpm run typecheck`, `pnpm test` (tokens build, ESLint,
  Jest, then the production bundle of both platforms against the size budget), `pnpm run audit` (needs the registry). Measured in the pinned image (`--cpus 2`, `--memory 6g`, the
  network off): typecheck 5 s and `pnpm test` 55 s on an idle host (12 Jest suites, 169 tests; the two exports are about 30 s of it; 6 GB was given to the container, the peak was not measured). On the shared host while other jobs
  kept its load average above 50, the same `pnpm test` took 5 min of wall clock for 97 s of CPU: the 110 s rule holds for the work, not for a saturated machine.

## Decisions (versions checked against the registry on 2026-12-08; every one at least 7 days old, as the root's `minimumReleaseAge` requires)

| Question | Choice | Why |
|---|---|---|
| Stack | React Native with Expo, managed workflow, TypeScript | the orchestrator's decision: the repository's default frontend is React, the design system's tokens and the shared `format` and `api-client` are consumed as they are, and one toolchain (Node, pnpm, the same lockfile policy) serves it |
| Expo SDK | **58** (`expo` 58.1.0) | the current SDK ([docs.expo.dev/versions/latest](https://docs.expo.dev/versions/latest/): SDK 58, React Native 0.88, React 19.3.0). `expo` 58.1.1 was published 2026-12-02, six days before this check, so the catalog takes 58.1.0 (2026-11-26) |
| React Native / React | `react-native` 0.88.1, `react` and `react-dom` **19.3.0** | the pair the SDK pins (`expo/bundledNativeModules.json`). The default catalog's React is 19.3.1 (the web apps); React Native bundles the renderer of one exact React version and refuses another, so the app takes `react` from a NAMED catalog `rn` (`catalog:rn`, as web-vue takes `ts6`). `react-dom` is there only because `jest-expo` requires `react-server-dom-webpack`, whose peer is `react-dom`, and the workspace has strict peers |
| New Architecture | on, nothing to configure | in SDK 58 it is the only architecture; `app.json` carries no `newArchEnabled` key |
| JavaScript engine and bundle | Hermes bytecode (`.hbc`) | what `expo export` writes by default; the bundle gate checks the Hermes magic number |
| Monorepo and pnpm | the root's settings, UNCHANGED: isolated `node_modules`, strict peers, no `node-linker`, no `.npmrc` | [Expo's monorepo guide](https://docs.expo.dev/guides/monorepos/): pnpm isolated installs are supported from SDK 54 and Metro is configured for monorepos automatically from SDK 52, so `metro.config.cjs` is `getDefaultConfig(__dirname)` and nothing else. Measured: `expo export` for both platforms works in the isolated layout. No hoisting is needed, so nothing is loosened for the other units |
| Install scripts | none run (`--ignore-scripts`); the root's `onlyBuiltDependencies` stays empty | measured: the 895 packages of the lock install under `strictDepBuilds` with scripts off and none asks for approval. The cost: none found. If a future Expo package needs a postinstall, it goes in the root list with a `# reason:` line, as the root's check requires |
| Type check | `tsc` on TypeScript **6.0.3** (`catalog:ts6`) | `typescript-eslint` 8.74 declares `typescript <6.1.0`; the same named catalog web-vue uses. `skipLibCheck` is on for this app: `@types/node` and React Native's own globals declare `fetch`, `URL`, `Blob` differently (TS2300, TS2403, TS2430 inside `.d.ts` files) and `react-native-safe-area-context` 5.11.1's declarations name a React Native path 0.88.1 no longer has (TS2307, TS2694). Measured; only `.d.ts` files are skipped |
| Lint | ESLint 10.16 with `typescript-eslint` `recommended`, `eslint-plugin-react-hooks` 7.1.1 (`recommended`), `@react-native/eslint-plugin` 0.88.1, plus the zone and security rules and two `no-restricted-syntax` selectors on `index.ts` (a computed or bare `process.env` is refused: the behaviour of `eslint-plugin-expo`'s `no-dynamic-env-var` and `no-env-var-destructuring`, which is NOT installed: its latest release 1.2.1 declares `eslint ^9.24.0` as a dependency, outside the workspace's ESLint 10, so `make lock-verify` cannot accept the locked edge); inline config comments are refused (`noInlineConfig`) | **`eslint-config-expo` (the Expo preset) cannot be used**: pnpm stops with `ERR_PNPM_TRUST_DOWNGRADE` for its dependency `eslint-import-resolver-typescript@3.10.1` under the root's `trustPolicy: no-downgrade`, and `@react-native/eslint-config` declares `eslint ^8 \|\| ^9` against the root's 10. The install policy is not loosened for one unit; the plugins above are what the presets would have given, minus their import and accessibility plugins |
| Unit tests | Jest 30.5.2 with the `jest-expo` 58 preset, React Native Testing Library 14.1.0 (over `test-renderer` 1.3.1) | the Expo-supported runner; the library queries by role and name, so the tests check what a screen reader is given. A run with zero tests is red (Jest's default; `passWithNoTests` is refused by the check); a skipped or focused test is refused by the guard |
| SDK compatibility | `test/sdk-compat.test.ts` | `expo install --check` prints "Dependency validation is unreliable in offline-mode" and returns 0, so it proves nothing here; the test reads the installed SDK's own `bundledNativeModules.json` and holds every package this app has in it to the SDK's range |
| Navigation | none | the slice has one fixed screen and no navigation state (web-react says the same: taking the account from the address "needs a router"). A second screen is the next step, with its own decision (Expo Router or React Navigation) |
| State | `useRemote` + the opaque `Remote` handle, byte for byte web-react's | the same design as the web apps; `DataView` is the only reader |
| Device e2e | **Maestro** flows, opt in, never run by a gate | see "End to end on a device" |
| Updates | Expo's over-the-air updates are OFF: `expo-updates` is not a dependency, `app.json` has `updates.enabled: false` | see "Over-the-air updates" |
| Budget | `scripts/bundle-check.ts` after `expo export` on both platforms, at the end of the unit's `test` | measured: the Hermes bundle is 981,943 bytes gzip (android) and 978,395 (ios), 2.25 MB raw; the budget is 1,080,000 (10% headroom); the metadata file 144 bytes, budget 300. A file class with no budget is red |
| Dependency audit | `pnpm audit --prod --audit-level=high` as the `audit` script (the root workflow's `audit` job runs it once for the whole workspace, fatal; see the root README, "Dependency audit"), plus the deny list in the module check (no navigation, state, HTTP, date, utility, styling, storage, WebView or updates library) | `audit` needs the registry |
| Workflow | none of its own | the root's `monorepo-ci.yml` (read-only permissions, actions pinned by SHA, no schedule) discovers the unit |

Sources: the Expo documentation pages linked above and [Expo environment variables](https://docs.expo.dev/guides/environment-variables/) (only `EXPO_PUBLIC_` names are inlined, only as static
`process.env.NAME`), [SecureStore](https://docs.expo.dev/versions/latest/sdk/securestore/) (Keychain on iOS, Keystore-encrypted preferences on Android; the `keychainAccessible` levels),
[code signing for updates](https://docs.expo.dev/eas-update/code-signing/), the [OWASP MASVS](https://mas.owasp.org/MASVS/) control groups (STORAGE, NETWORK, PLATFORM, CODE, RESILIENCE; the mapping below),
and the npm registry's own metadata (versions and publish times) read in the pinned container on 2026-12-08.

### Pins

The unit's third-party dependencies, as the root's catalog pins them (exact; the check compares this block with the catalog and the manifest):

```pins
@babel/core 7.29.16
@react-native/eslint-plugin 0.88.1
@react-native/jest-preset 0.88.1
@testing-library/react-native 14.1.0
@types/jest 30.0.0
@types/node 26.6.6
@types/react 19.3.0
babel-preset-expo 58.0.27
eslint 10.16.0
eslint-plugin-react-hooks 7.1.1
expo 58.1.0
expo-build-properties 58.0.12
expo-secure-store 58.0.3
expo-system-ui 58.0.7
jest 30.5.2
jest-expo 58.0.16
react 19.3.0
react-dom 19.3.0
react-native 0.88.1
react-native-safe-area-context 5.11.1
react-server-dom-webpack 19.3.0
test-renderer 1.3.1
typescript 6.0.3
typescript-eslint 8.74.0
```

## What it consumes from the design system, and what changed there

**Nothing changed in the design system.** It already ships a framework-neutral export of the tokens: `@<SCOPE>/tokens/json` (`dist/tokens.json`, values by dotted path, one table per
theme), generated from the same DTCG sources as the CSS the web apps load. React Native cannot read CSS, so `src/ui/tokens.ts` reads that JSON and converts it: a `rem` length to points
at the CSS root size of 16, a hex colour as it is, a weight as a numeric string, light and dark from the two theme tables. A missing or malformed token throws at start-up with its path. The
JSON is a build output (`pnpm --filter @<SCOPE>/tokens run build`, which `pnpm test` runs first); `typecheck` does not need it. The design-system selftests and the checks of web-react
and web-vue are unaffected because no file of theirs changed (proven in the registration run, below).

Not consumed: the CSS (`@<SCOPE>/theme/css`), the React components (`@<SCOPE>/ui`), the font stacks (a CSS font stack is not a React Native font name: the system font is used), shadows, motion and breakpoints (the slice
needs none). The design system's rule "no raw value" is carried over as two gates: the guard refuses a raw colour or number in a style anywhere but `src/ui/tokens.ts`, and the module check holds
the same on the files.

### Parity table (the React Native `Button` against the web React `Button`)

Only `Button` is built: it is the one component the slice uses (Refresh, Try again). The rest of the design system's components have no React Native counterpart yet; a screen that needs one writes it
over the same tokens and adds its row here.

| Aspect | React `Button` (web) | React Native `Button` (`src/ui/Button.tsx`) | Proven by |
|---|---|---|---|
| Element, role | native `<button type="button">` | `Pressable` with `accessibilityRole="button"`; the name is the label (a string child becomes `accessibilityLabel`), never the text of a decorative icon | `Button.test.tsx` |
| Variants | `primary`, `secondary`, `destructive` | the same list; colours default, pressed and disabled from `color.action.<variant>.*` (there is no hover on a touch screen, so `hover` is not used) | `Button.test.tsx` (all 12 variant x size styles) |
| Sizes | `sm`, `md`, `lg`, `xl` | the same; `minHeight` is `controlHeight.<size>`, and a size shorter than `lg` gets a hit slop up to it (the web button has no such need) | `Button.test.tsx` (touch target) |
| Loading | `aria-busy`, `aria-disabled`, still focusable (not `disabled`), `onClick` not called | `accessibilityState={{ busy: true, disabled: true }}`, the Pressable is NOT `disabled`, `onPress` not called | `Button.test.tsx` |
| Loading wins over the caller | the component's `aria-busy`/`aria-disabled` replace the caller's | the same, for `aria-busy`, `aria-disabled`, `accessibilityState` and `disabled`, removed at RUN time as well as by the type. The bug found in web-vue's Button (caller attributes bound after the component's) is closed here, and so is the one specific to React Native: `disabled={false}` overrides `accessibilityState.disabled` inside `Pressable` | `Button.test.tsx` (both, each with a mutation) |
| Disabled | native `disabled` | `disabled` prop: system-disabled, announced as disabled, `onPress` not called | `Button.test.tsx` |
| Spinner placement | beside the label, or over the leading icon, or over the trailing icon when it is the only content | the same three cases with `ActivityIndicator`, hidden from assistive technology | `Button.test.tsx` |
| Icons | `leadingIcon` / `trailingIcon`, decorative | the same props, hidden from assistive technology | `Button.test.tsx` |
| Empty content | `null`, `false`, `''` render no label and no icon | the same | `Button.test.tsx` |
| Keyboard | native Enter and Space | not applicable on a touch screen; an external keyboard or switch control activates a focused `Pressable` through the system | NOT proven (no device) |
| Focus ring | `:focus-visible` outline | none: React Native has no focus-visible state and the system draws its own | NOT matched |
| Other attributes | every native attribute passes through | the `Pressable` props pass through except the six the component owns (`accessibilityState`, `aria-busy`, `aria-disabled`, `disabled`, `accessibilityRole`, `hitSlop`) and `style`/`onPress`/`children`, which it types itself | `Button.test.tsx` |
| `ref` | plain prop (React 19) | not forwarded; no screen needs it | not matched |

## Security posture (each line is a gate, not prose; MASVS group in brackets)

| Posture | Gate | Red control |
|---|---|---|
| No secret in the bundle: only `EXPO_PUBLIC_*` names reach the client, read as static `process.env.EXPO_PUBLIC_NAME` in `index.ts`, exactly one (`EXPO_PUBLIC_API_BASE_URL`) [CODE, STORAGE] | guard `env-by-name`, ESLint selectors `ENV_BY_NAME` on `index.ts` (computed or bare `process.env`), module check `bundle-exposure`, and the bundle gate scanning the real `.hbc` of both platforms for secret patterns (private keys, cloud keys, tokens, JWTs, credentials in URLs, secret-named public variables) and for a build variable without the public prefix | selftest + `bundle-rules.test.ts` + a real export with a planted secret (measured, below) |
| No token in plain storage; secrets only through the `SecretStore` port, backed by `expo-secure-store` (Keychain / Keystore) with `WHEN_UNLOCKED_THIS_DEVICE_ONLY` [STORAGE] | guard `plain-storage`, ESLint restricted imports (AsyncStorage, MMKV), module check deny list; `secureStore.test.ts` | selftest + guard fixtures |
| No `eval`, `new Function`, dynamic `require` or `import()` [CODE] | ESLint `no-eval`, `no-new-func`, `no-implied-eval`, `no-restricted-syntax`; guard `no-dynamic-code`, `dynamic-require` | guard fixtures |
| No deep links: no `scheme`, no intent filter, no associated domains in `app.json`; no `Linking`, `expo-linking` or router in source [PLATFORM] | module check `expo-config`, guard `no-deep-link`, ESLint restricted imports. An incoming link is untrusted input; adding a scheme means a validated allowlist of hosts and paths and a test for it | selftest |
| Cleartext HTTP refused in release: Android `usesCleartextTraffic: false` through `expo-build-properties`, iOS `NSAllowsArbitraryLoads: false` (the App Transport Security default, written out), and `readConfig` refuses an `http` API address unless it is a local address AND the build is a development build (`__DEV__`) [NETWORK] | module check `expo-config`, `config.test.ts`, guard `cleartext-literal`, `dev-flag` | selftest + tests |
| Over-the-air updates off: `updates.enabled: false`, no `expo-updates`, no `runtimeVersion`, no update URL [CODE] | module check `expo-config`, ESLint and guard `no-updates` | selftest |
| No WebView, no embedded browser [PLATFORM] | module check deny list, ESLint restricted imports, guard `no-webview` | selftest + guard fixtures |
| Errors rendered without leaking: one fixed wording per error view, none read from a response; one fixed crash message from the error boundary [CODE, PRIVACY] | `AccountSummary.test.tsx` (the schema issue path and request id never appear), `App.test.tsx` (the crash message holds nothing of the error) | mutation of the wording in the registration run |
| Network timeouts and cancellation: every request has the 10 s timeout of `config.ts` (the api-client's `timeoutMs`) and an `AbortController` aborted by unmount, a new key and a reload [NETWORK] | `useRemote.test.tsx`, `AccountSummary.test.tsx` (unmount aborts) | test |
| Logging: none. The web apps have no redaction helper, so there is nothing to port; `console` is refused outright, because a log line can hold an account, a URL or a token [PRIVACY] | ESLint `no-restricted-syntax`, guard `no-console` | guard fixtures |
| Every top-level screen renders through `ui/Screen` (safe area, the theme's page background, a scroll view): the start-up error and the crash screen paint the token themselves and do not depend on the native root; font scaling is never disabled or capped [PLATFORM] | guard `screen-root` and `font-scaling`, ESLint `no-restricted-syntax`, module check `screen-layout`; `Screen.test.tsx` renders each screen in the light and the dark appearance and asserts the page background and the text colour | guard fixtures + selftest |
| Dependency policy identical to the web modules: exact versions through the root catalog, frozen install, scripts off, release age 7 days, trust policy, a deny list, an audit script [CODE] | module check `manifest`, `pins`, `deny-list`; the root's settings check | selftest |
| Android `allowBackup: false` [STORAGE] | module check `expo-config` | selftest |

Not covered by any gate here (MASVS-RESILIENCE and the platform hardening around it): certificate pinning, root and jailbreak detection, obfuscation, screenshot protection, biometric gating of the secret store, a release signing
configuration and a store review. The template makes no claim there.

### Over-the-air updates

Off by default, and the reason is the trust boundary: an update replaces the JavaScript of an installed app, so whoever can publish one can run code in every install. `expo-updates` is not installed and the config says
`updates.enabled: false`. Turning it on needs, at least: the package, `updates.url` and a `runtimeVersion` policy, **code signing** of every update (a certificate embedded in the build and `eas update --private-key-path`, which
Expo documents as needing a paid plan), a decision about who holds the private key, and a rollback plan. The module check refuses the package and the config keys until the README stops saying "off".

### Deep links

None are configured. `app.json` has no `scheme`, no Android intent filter and no iOS associated domains; source may not use `Linking` or `expo-linking`. The slice shows one fixed account, so no link is needed.

## End to end on a device (opt in; not part of any gate)

Choice: **Maestro**. Its flows are YAML, run against a built or development app on an emulator, simulator or device with the app's `testID`s (`id:`), and need no change to the native project or the app's code. Detox
would put JavaScript test code, a native build configuration and a test-specific build in the app; for a template with four flows that is cost without benefit. The flows are in `apps/mobile/e2e/maestro/` and are
**never run by a gate or by this module's author**. What the gate does: `test/maestro.test.ts` and the module check parse each flow and fail when a flow names a different `appId` than `app.json`, uses a script, or
points at a `testID` that is not in `src/` (a flow that references a missing id is red); `e2e/fake-api.ts` answers the recorded `api-client` fixtures (`ready`, `flaky`: the first answer is a 502, `down`) and is tested as a pure function.

To run them yourself: `node apps/mobile/e2e/fake-api.ts flaky`, a development build whose `EXPO_PUBLIC_API_BASE_URL` points at it (`http://10.0.2.2:8787/v1` from an Android emulator; a development build may use http to a
local address, a release build may not), then `maestro test apps/mobile/e2e/maestro/account-retry.yaml`. Maestro is installed by you; it is not a dependency of the repository.

## Check on a device

Things the gates cannot see and a person with a phone must look at once (none was run):

- **Dark mode on Android: `expo-system-ui` 58.0.7 IS installed** (the SDK 58 pin, a catalog entry like every dependency). `app.json` sets `userInterfaceStyle: "automatic"`, and the Expo documentation says the property is ignored on Android without that package ([color themes](https://docs.expo.dev/develop/user-interface/color-themes/): in a development build "you must install `expo-system-ui`"; [SystemUI](https://docs.expo.dev/versions/latest/sdk/system-ui/): the config plugin applies the setting, and it cannot change at run time). What is proven here is the dependency, its pin and the SDK compatibility test; NOT that Android follows the system appearance: that needs a development build on a device or an emulator. Every screen still paints the theme's page background itself (`ui/Screen`), so the screens follow the system appearance through the JavaScript side (`useColorScheme`); what can still look wrong is the native root view behind them (a flash on start, the area behind the keyboard).
- Large text: set the system font size to the maximum and open each screen: the content scrolls and nothing is clipped; no `allowFontScaling={false}` or `maxFontSizeMultiplier` exists in the source (guard rule `font-scaling`, ESLint).
- A notched phone: the title is below the status bar on every screen (`Screen` is a safe-area view).
- Both appearances, on both platforms, for the start-up error and the crash screen too (no AppBoundary crash can be provoked from the UI; the tests render it).

## What a team gives up compared with the web templates

- A second toolchain's worth of weight in one repository: Expo, Metro, Hermes, the native projects (generated, never committed: `ios/` and `android/` are ignored) and a 600 MB `node_modules`.
- TypeScript 6 beside 7 and React 19.3.0 beside 19.3.1 until the tooling and the SDK line up with the default catalog (two named catalogs, `ts6` and `rn`).
- The Expo ESLint preset (see Decisions): the lint is smaller than Expo's own.
- Only `Button` exists as a component; every other design-system component is hand-ported and its parity is the team's to prove.
- Assembling the mobile app assembles web-react's React app too.
- No navigation, no deep links, no secure sign-in in the slice: each is a decision with its own gates.
- The dead catalog entries: an assembly WITHOUT the mobile app still carries its catalog entries and the `rn` catalog, unused (the root has one catalog file; the same cost web-vue states).

## Not proven

- **No run on a device or a simulator.** The Jest tests render the component tree in a test renderer, not a native view hierarchy: layout, touch handling, text clipping, safe-area insets, dark-mode switching and the native modules (`expo-secure-store`
  is mocked in its test) are unproven. Nothing proves the app starts.
- **No native build** (EAS, Gradle, Xcode, `expo prebuild`): `app.json` is validated by the module check and read by `expo config`, but `usesCleartextTraffic`, `allowBackup` and the App Transport Security keys reaching the generated native projects is unproven.
- **No store packaging**, signing, or review.
- **No real accessibility run**: roles, names and states are asserted on the rendered tree; VoiceOver and TalkBack announcements, focus order, `accessibilityLiveRegion` on Android and `announceForAccessibility` on iOS are unproven, and so is the 48-point touch target on a real screen.
- The JavaScript bundle is exported for both platforms on Linux (Hermes bytecode and all); that is the bundle, not an app. Whether the iOS export matches what a Mac would produce is unproven.
- `expo install --check` and `expo-doctor` do not validate offline (the first says so); `sdk-compat.test.ts` is the offline stand-in for the version ranges, not for the doctor's other checks (native config, duplicate native modules, app config schema).
- The bundle scan's limits: the scan reads the bytes of the export for secret-looking strings (private key blocks, cloud and token prefixes, JWTs, bearer strings, credentials in URLs). It has two limits, stated plainly: a secret split across strings, or built at run time (`['AK', 'IA'].join('')`), is out of reach, and the patterns are used without word anchors (Hermes packs its strings back to back, so an anchored pattern missed a planted key), which means the Bearer and credential-in-URL patterns can match across two neighbouring strings of the packed table once a team adds sign-in. That fails closed: the cost is noise, not a hole.
- The guard is text recognition, not analysis. Residual: a template literal's `${}` parts are not scanned; a value built from pieces can still name a forbidden API; a style value computed from a variable that holds a number is not seen.
- `pnpm audit --prod` runs in the root workflow's `audit` job (production dependencies only; dev dependencies are not audited), and the 7-day release age is the only protection against a fresh malicious release beyond the lockfile.
- The root's CI job for the unit: measured in containers only, as for web-react (this is not a claim about the platform).
- A single flaky observation: a bind-mounted directory read right after it was deleted and recreated served a stale listing twice in the author's container loop; a pause after the sync removed it. It is the harness, not the app, and is not proven beyond that.
- `make lock` is not shipped: the lockfile is the repository's, generated after assembly, as for every module.
