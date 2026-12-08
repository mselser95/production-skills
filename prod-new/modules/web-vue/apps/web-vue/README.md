# web-vue (`apps/web-vue`)

The Vue 3 alternative to `apps/web`: the same account screen over the same `@ds-scope/api-client` and `@ds-scope/format`, styled by the design
system's stylesheets (`@ds-scope/theme/css` and `@ds-scope/ui/css/Button`), built with Vite. React stays the default frontend of a new repository;
this app is the alternative.

## Commands (in this directory, after `pnpm install --frozen-lockfile --ignore-scripts` at the repository root)

```
pnpm run typecheck      # vue-tsc (TypeScript 6, the `ts6` catalog), the root's `make check-fast`
pnpm test               # ESLint, then Vitest: the root's `make test`
pnpm run lint           # ESLint alone
pnpm run build          # needs the theme built first: pnpm --filter @ds-scope/theme run build; vite build, then the bundle budget
pnpm run e2e:prepare && pnpm run e2e   # in the runner image of e2e/runner-image: type check, the browser tier, then the size budget on the build it served
pnpm run flows:check    # the acceptance spec, e2e/flows.yaml and the tagged tests agree
pnpm run audit          # pnpm audit, needs the registry; no CI job runs it (the root has an audit step for Python only)
```

## Layout and the layer rule

- `src/main.ts` validates the configuration (`src/config.ts`: `VITE_API_BASE_URL`, https or a local address, never a default) and mounts. Tests never import it.
- `src/wiring.ts` is the one file that names an endpoint and hands the browser's `fetch` to the client; `src/source.ts` is the seam a screen sees.
- A screen (`src/screens/*.vue`) calls `useRemote(() => key, fetcher)` and renders `<DataView>`; it writes all four slots (`loading`, `empty`, `error`,
  `ready`) and `:is-empty`. Only `DataView.vue` opens the handle (`openRemote.ts`). `ErrorNotice.vue` is the only place that words an error.
- `src/ui/Button.vue` is the Vue counterpart of the design system's `Button`; it imports the design system's own stylesheet and adds none.
- `test/guard.test.ts` holds the rules of `test/support/rules.ts` (no raw HTML, no dynamic code, no storage, no console, no raw colour or length,
  builds variables read by name, safe links, allowed imports, no skipped test). Every rule has a bad and a good fixture there.

## Adding a screen

1. `src/screens/<Name>.vue` taking `source: Source` and its ids as props; `useRemote(() => ['name', id], (signal) => source.getThing(id, signal))`.
2. Render `<DataView>` with all four slots and `:is-empty`; put the error slot through `<ErrorNotice>`.
3. Add the endpoint to `Source` and to `src/wiring.ts`, a fake to `test/support/fakes.ts`, a test beside `AccountSummary.test.ts`.
4. A flow in `e2e/flows.yaml` and a spec tagged `@flow:<id>`; `pnpm run flows:check`.

Environment: `VITE_API_BASE_URL` only (see `.env.example`); a `VITE_` variable is copied into the public bundle, never put a secret there.
Security: no `v-html` (lint error and guard rule), a Content-Security-Policy meta in `index.html`, no inline script or style.

Not proven here: the audit in CI (see above), the CSP in `vite dev` (the policy is dropped from the dev page on purpose), and any rule beyond text recognition (see the module README).
