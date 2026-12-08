# mobile (`apps/mobile`)

The React Native (Expo, TypeScript) alternative to `apps/web`: the same account screen over the same `@ds-scope/api-client` and `@ds-scope/format`,
styled with the design system's tokens (`@ds-scope/tokens/json`), for iOS and Android. React stays the default frontend of a new repository; this app is the mobile client, and the web apps are unchanged.

## Commands (in this directory, after `pnpm install --frozen-lockfile --ignore-scripts` at the repository root)

```
pnpm run typecheck   # tsc (TypeScript 6, the `ts6` catalog), the root's `make check-fast`
pnpm test            # builds the tokens, ESLint, Jest (jest-expo) + React Native Testing Library, then the bundle gate: the root's `make test`
pnpm run lint        # ESLint alone
pnpm run bundle      # the bundle gate alone: `expo export` for android and ios, size budget, secret and dev-module scan
pnpm run audit       # pnpm audit, needs the registry; no CI job runs it
pnpm start           # Expo's dev server (needs a device or simulator and a development build; not part of any gate)
```

`pnpm test` builds the design-system tokens first (`pnpm --filter @ds-scope/tokens run build`): the app imports their JSON export, and `typecheck`
does not need it (`src/ui/tokens-json.d.ts` declares its shape; `test/tokens.test.ts` proves the declaration matches the real file).

## Layout and the layer rule

- `index.ts` reads the ONE build variable by name (`process.env.EXPO_PUBLIC_API_BASE_URL`), validates it (`src/shared/config.ts`), and registers `Root`. Tests never import it.
- `src/ui/`: primitives (`Button`, `AppText`, `useTheme`) and the token module (`tokens.ts`, the only file that holds a design number or colour). Imports nothing of the app.
- `src/shared/`: the seam to the backend and the device. `source.ts` (what a screen knows about the API), `wiring.ts` (the one file that names an endpoint and hands `fetch` to the
  client), `config.ts`, `remote.ts`/`useRemote.ts`/`openRemote.ts` (the opaque remote-data handle), `DataView.tsx` (the only reader of the handle), `secureStore.ts` +
  `expoSecureStore.ts` (the port and the keychain adapter). `source.ts`, `remote.ts`, `openRemote.ts`, `useRemote.ts`, `locale.ts` and `wiring.ts` are web-react's files, byte for byte.
- `src/features/account/`: the screen. Takes a `Source` as a prop, writes all four states, and words every error in `ErrorNotice.tsx`.
- The zones are ESLint `no-restricted-imports` rules (`eslint.config.js`): ui imports no shared/feature; shared imports no ui/feature; a feature imports ui only through `src/ui/index.ts` and never the wiring.
- `test/guard.test.ts` runs the rules of `test/support/rules.ts` (raw colour of any `*Color` property or prop, raw number in a style, a top-level screen outside `Screen`, font scaling off, secrets, plain storage, WebView, links, OTA updates, dynamic code, console, environment by name, ...) over the real source and over a bad and a good fixture per rule.
- `e2e/maestro/*.yaml` are the device flows (opt in; never run by a gate), `e2e/fake-api.ts` answers the recorded fixtures for them.

## Adding a screen

1. `src/features/<name>/<Screen>.tsx` taking `source: Source` and its ids as props; `useRemote([...key], (signal) => source.getThing(id, signal))`.
2. Render `<DataView>` with all four slots and `isEmpty`; put the error slot through an `ErrorNotice`-style component that words every error view.
3. Add the endpoint to `Source` and `src/shared/wiring.ts`, a fake to `test/support/fakes.ts`, a test beside `AccountSummary.test.tsx`, `testID`s for the elements a flow needs, a flow in `e2e/maestro/`.
4. A second screen needs navigation: add it as a decision (the README of the module says why this template has none).

Environment: `EXPO_PUBLIC_API_BASE_URL` only (see `.env.example`); an `EXPO_PUBLIC_` variable is copied into the JavaScript bundle that ships on the device, never put a secret there.

Bundle scan limits: `pnpm run bundle` reads the bytes of the export for secret-looking strings (private key blocks, cloud and token prefixes, JWTs, bearer strings, credentials in URLs). It has two limits, stated plainly: a secret split across strings, or built at run time (`['AK', 'IA'].join('')`), is out of reach, and the patterns are used without word anchors (Hermes packs its strings back to back, so an anchored pattern missed a planted key), which means the Bearer and credential-in-URL patterns can match across two neighbouring strings of the packed table once a team adds sign-in. That fails closed: the cost is noise, not a hole.

Every top-level screen is a `<Screen>` (`src/ui/Screen.tsx`): safe area, the theme's page background, a scroll view. Dark mode on Android needs `expo-system-ui`, which is installed (module README, "Check on a device": not run on a device).

Not proven here: everything that needs a device or a simulator (see the module README, "Not proven").
