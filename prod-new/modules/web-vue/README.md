# web-vue

The Vue 3 alternative to the web-react application: ONE application, `apps/web-vue` (unit `web-vue`, `kind: app`, `language: ts`), the same account
screen as `apps/web` feature for feature (loading, ready, error views, a retry that moves focus, one live region, a startup error page), over the
SAME two framework-free packages (`@<SCOPE>/format`, `@<SCOPE>/api-client`, from web-react) and styled by the SAME design system.

**The default frontend of a new repository is still React (`web-react`).** web-vue is the alternative a team picks on purpose; nothing in the
monorepo root, the architect cards or the demo changed their default.

## Use

- `requires`: `monorepo-root`, `design-system` AND `web-react`. The third is a cost, stated plainly: `format` and `api-client` live in web-react,
  so assembling web-vue also assembles web-react's React app. Moving those two packages to a module of their own would remove that and touch
  web-react's selftests; it was not done here. The unit ids differ (`web` and `web-vue`), so the two apps coexist in one repository.
- One slot, `SCOPE`, the same slot the siblings declare; give it once. The package is `@<SCOPE>/web-vue`.
- The root's CI is the workflow: the unit is a TypeScript app, so the root discovers it (`make check-fast` = `vue-tsc`, `make test` = ESLint then
  Vitest, and the browser tier is its own CI job from `e2e/runner-image`). This module adds no workflow, no schedule and no root file.
- In the assembled repository: `make lock`, `pnpm install --frozen-lockfile --ignore-scripts`, then in `apps/web-vue`: `pnpm run typecheck`,
  `pnpm run lint`, `pnpm test`, `pnpm --filter @<SCOPE>/theme run build && pnpm run build` (type-checked bundle plus the size budget),
  `pnpm run e2e:prepare && pnpm run e2e` (in the runner image), `pnpm run audit` (needs the registry).

## What it consumes from the design system, and what changed there

Read before choosing: the design system ships (1) tokens, (2) a theme package that emits ONE stylesheet of custom properties
(`@<SCOPE>/theme/css`, framework-free), and (3) React components in `packages/ui`, each with its own plain stylesheet (`Button.css`, BEM classes
`ds-button`, `ds-button--primary`, all values `var(--ds-...)`) imported by the component's `.tsx`. (1) and (2) were already neutral. (3)'s
stylesheets could not be reached from outside: `packages/ui` exported only `./src/index.ts`, which is React.

The one change to the design system, additive: `packages/ui/package.json` gained the export `"./css/*": "./src/components/*/*.css"`, so
`@<SCOPE>/ui/css/Button` is the design system's own `Button.css`. The `.` entry, the files and the components are untouched, so a React consumer
gets exactly what it got. Proven by `ds-ui-selftest.sh` (its manifest line now names the second export), by `ds-gallery` and the ui package's own
suites staying green, and by web-react's own check staying green. The ui README says what the export is for. Nothing is forked: web-vue holds no
token, no colour, no copy of a component stylesheet; its `app.css` is the web-react file, byte for byte, and every value in it is `var(--ds-...)`.

### Parity table (the Vue `Button` against the React `Button`)

Only `Button` is built: it is the one component the slice uses (the Refresh button, the retry button). The brief's list (input, form field, dialog,
table, layout shell) is not in web-react's slice either, so there is nothing to match feature for feature; a screen that needs one writes the Vue
component the same way, thin, over the same stylesheet (`@<SCOPE>/ui/css/<Name>`), and adds its row here.

| Aspect | React `Button` | Vue `Button` (`src/ui/Button.vue`) | Proven by |
|---|---|---|---|
| Element, default type | native `<button type="button">` | the same, `type` prop (`button`, `submit`, `reset`) | `Button.test.ts` |
| Variants | `primary`, `secondary`, `destructive`, class `ds-button--<variant>` | the same list, same class | `Button.test.ts` (all 12 variant x size classes) |
| Sizes | `sm`, `md`, `lg`, `xl`, class `ds-button--<size>` | the same | `Button.test.ts` |
| Loading | `aria-busy`, `aria-disabled`, still focusable (not `disabled`), `onClick` not called, a submit button does not submit | the same: `click` is declared in `emits` and re-emitted only when not loading, the native event is `preventDefault`ed | `Button.test.ts` (click, form submit, focus) |
| Spinner placement | beside the label, or over the leading icon, or over the trailing icon when it is the only content | the same three cases, same classes (`ds-button__spinner`, `ds-button__icon--busy`) | `Button.test.ts` |
| Icons | `leadingIcon` / `trailingIcon` props, decorative (`aria-hidden`), name from the label | slots `leadingIcon` / `trailingIcon`, decorative | `Button.test.ts` |
| Empty content | `null`, `false`, `''` render no label and no icon | an empty or comment-only slot renders none | `Button.test.ts` |
| Keyboard | native: Enter and Space | native | `Button.test.ts` |
| Other attributes | every native attribute passes through | passes through (`inheritAttrs`) | `Button.test.ts` |
| `ref` | `ref` is a plain prop (React 19) | NOT the same: a template ref on the component gives the component instance, not the element | not matched; no screen needs it |
| `aria-busy` / `aria-disabled` set by the caller while loading | the component's value wins | the same: `inheritAttrs: false`, the caller's attributes are bound first and the component's two aria values after them (the gap of an earlier version, closed) | `Button.test.ts` (both attributes, both states) |

The rest of the design system's components (Input, Callout, DataTable, Dialog-like Menu, ...) have no Vue counterpart yet.

## Decisions (versions checked against the registry on 2026-12-08, all at least 7 days old as the root's `minimumReleaseAge` requires)

| Question | Choice | Why |
|---|---|---|
| Framework | Vue 3.5.46, Composition API, `<script setup lang="ts">` | the brief; the runtime-only build ships (templates are compiled at build time), so nothing evaluates a string as code and the CSP needs no `unsafe-eval` |
| Bundler | Vite 8.3.8 (the catalog's) with `@vitejs/plugin-vue` 6.0.11 | same bundler as web-react, same `VITE_` exposure rule, source maps off |
| Type check | `vue-tsc` 3.3.14 on TypeScript **6.0.3** | `vue-tsc` and `typescript-eslint` need the TypeScript JavaScript API, which TypeScript 7 (the catalog default, native) does not have; `typescript-eslint` 8.74 declares `typescript <6.1.0`, and the workspace has strict peers. A named catalog `ts6` holds the one extra pin; every other unit stays on 7.0.2. `monorepo_check` accepts `vue-tsc` as the compiler of `typecheck` (same flags as `tsc`) |
| Lint | ESLint 10.16.0, `eslint-plugin-vue` 10.13.0 `flat/essential`, `@vue/eslint-config-typescript` 14.9.0 | the official presets; `vue/no-v-html` is an error, inline config comments are refused (`noInlineConfig`). `strongly-recommended` is layout, a formatter's job, and web-react has no formatter either, so there is none here |
| Lint wiring | `test` is `eslint . && vitest run` | the root runs only `typecheck` and `test` of a TypeScript unit; chaining keeps lint inside the root's gates without a root change (`&&`, so the status is the first failure) |
| Unit tests | Vitest 5.1.1, Vue Testing Library 8.1.0 over `@vue/test-utils` 2.6.0 | the brief; same runner as web-react. 0 tests is red (vitest default), `.only` is refused by config, skips are refused by the guard |
| End to end | Playwright 1.65.1 + axe in the runner image web-react pins (same digest), the SAME specs, fixtures, ports, projects and accessibility policy | the support files are copies; the check holds them equal to web-react's (comments aside), so the two apps cannot drift into different tiers |
| Router, Pinia | none | the slice has one fixed screen and no shared state (web-react says the same: taking the account from the address "needs a router, which is not here yet"). Adding them is the next step, not a template cost |
| Remote data | `useRemote(() => key, fetcher)` returns a computed `Remote`; `DataView.vue` is the only reader | the same opaque-handle design as React; the key is a getter because Vue tracks reads |
| CSP | a `<meta>` policy in `index.html`: `default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self' <api origin>` | the e2e tier runs the production build under it, and its console guard fails on any violation: a build that needs an inline script, `eval` or an inline style fails the tier. The meta is dropped from the DEV page only (`apply: 'serve'`): the dev server injects `<style>` tags that `style-src 'self'` blocks (measured: three CSP errors, unstyled page). See "style-src" below |
| Error boundary | `onErrorCaptured` in `App.vue` returns `false` and shows one fixed message; `app.config.errorHandler` swallows the rest | nothing of the error is shown or logged, because it can hold anything. The price: no error reporting at all (web-react has none either) |
| Budget | `scripts/budget.ts` after `vite build`, AND at the end of the `e2e` script on the build the tier just served (`.e2e-out/main`), which is the one thing the root's CI runs for this app besides `typecheck` and `test`: gzip bytes per file class against `scripts/budget.json` | measured: js 55393, css 2590, html 524 bytes gzip; budgets 62000 / 3000 / 700 (about 12% / 16% / 34% headroom). A file class with no budget is red |
| Navigation sinks | ONE validator with a BRANDED result (`SafeTarget`), ONE file that touches the sinks (`src/navigation.ts`) | `safeTarget(x)` returns `SafeTarget | null`; `appTarget('/a/{id}', { id })` and `linkTarget(x)` (for template bindings, `/` on refusal) return `SafeTarget`. `navigate`, `replaceWith`, `openWindow`, `pushHistory` and `replaceHistory` each take a `SafeTarget`, so a plain string, a concatenation (`/` + `/evil.test` is protocol-relative), `safeTarget(x) ?? y`, `\|\| y`, a template literal or a widening cast to `string` does not type-check; the opposite cast, `x as SafeTarget` (also `as unknown as`, `<SafeTarget>x`, a type predicate, an alias of the name), is refused by ESLint and the guard, since the type system cannot refuse it. The brand is minted in exactly one private function of the validator, and the CLASS of ways round it is refused in every other src file: any type assertion except `as const` (so `as unknown as`, `as T` of a generic and `<T>x` too), overload signatures and `declare` (the two forgeries `function mint(s): SafeTarget; function mint(s): string` and `function id<T>(x): T { return x as T }` both fail), and any mention of the type name outside the validator and the wrapper file. A type-aware ESLint pass (`eslint.typed.config.js`, `.ts` files only: the Vue plugin crashes with type information on `.vue`; `no-unsafe-argument`, `-return`, `-call`, `-assignment`, `-member-access`) refuses an `any` flowing into a wrapper, and because a `.vue` script is not covered by it, a `.vue` file may not import the wrappers at all (they are called from `.ts` composables). The type proofs are in `test/safeTarget.types.test.ts`, compiled by typecheck; removing the brand turns it red. The other files may not NAME a sink at all (ESLint `no-restricted-globals` and `no-restricted-syntax`, guard rule `navigation-sink`): `location`, `history`, `window`, `document`, `globalThis`, `open(`, `setAttribute`, `Reflect`, a router, an href/src/action property or key, computed keys and aliases included; two lines are exempt (wiring's `globalThis.fetch`, main's `document.getElementById`). A bound href/src/action must be exactly one `linkTarget(...)` or `appTarget(...)` call. The validator returns the canonical form of an in-app path (`/..//evil` is refused after resolving), allows `mailto:` with ONE plain address (no `,` `;` `%` `?` `#` `&`, so no extra recipient can ride in it) and `subject`/`body` only, rebuilt from the parsed parts with line breaks refused, an `https:` URL only for a listed origin, and refuses every other scheme, `//`, backslashes, whitespace, control characters and encoded spellings. A meta refresh is refused. The slice has no sink today, so the rule guards what a team adds |
| Dependency audit | `pnpm audit --prod --audit-level=high` as the `audit` script (run by the root workflow's `audit` job, once for the whole workspace, fatal on push and pull request; production dependencies only), plus the deny list in the module check (no router, store, HTTP, date, utility or styling library, no React) | `audit` needs the registry, so the root's offline gates do not run it; a human or a network job does |
| Workflow | none of its own | the root's `monorepo-ci.yml` (read-only permissions, actions pinned by SHA, no schedule) discovers the unit |

`style-src 'self'`, stated honestly: the build emits one stylesheet file and no inline style, and the app sets no style attribute (the guard refuses
`:style`, `style=` and `.style.`). Vue itself writes element styles through the CSSOM, which `style-src` does not govern, so a future `:style`
binding would still run, and the guard (not the CSP) is what stops it. The policy is a `<meta>`: it cannot carry `frame-ancestors` or
`report-uri`; a header set by the server that serves the files is the stronger place and is not part of this template.

### Pins

The unit's third-party dependencies, as the root's catalog pins them (exact; the check compares this block with the catalog and the manifest):

```pins
@axe-core/playwright 4.14.0
@playwright/test 1.65.1
@testing-library/dom 10.4.2
@testing-library/user-event 14.6.13
@testing-library/vue 8.1.0
@types/node 26.6.6
@vitejs/plugin-vue 6.0.11
@vue/compiler-sfc 3.5.46
@vue/eslint-config-typescript 14.9.0
@vue/test-utils 2.6.0
eslint 10.16.0
eslint-plugin-vue 10.13.0
jsdom 31.0.1
typescript 6.0.3
typescript-eslint 8.74.0
vite 8.3.8
vitest 5.1.1
vue 3.5.46
vue-eslint-parser 10.4.2
vue-tsc 3.3.14
```

## What a team gives up compared with the React template

- One more dependency set to keep current (Vue, vue-tsc, the Vue ESLint plugin) and TypeScript 6 beside 7 until `vue-tsc` and `typescript-eslint` support 7.
- `DataView` takes slots, so "a screen must write all four states" is a guard rule (`dataview-slots`), not a compile error as in React.
- Only `Button` exists in Vue; each other design-system component is hand-ported and its parity is the team's to prove.
- Assembling web-vue assembles web-react's React app too (the shared packages live there).
- The e2e support is a copy of web-react's, held equal by the check; a change to the tier is made twice.

## Not proven

- The root's CI job for the unit and the browser tier in CI: measured in containers only, as for web-react (this is not a claim about the platform).
- Other engines than Chromium, assistive technology, a real server's headers (the CSP is a meta tag), a production server's behaviour (`vite preview` is for checking a build, not for serving one).
- `pnpm audit` was clean on 2026-12-08 for the then-current advisories; it says nothing about tomorrow's.
- The parity table is proven by tests of the Vue component against the React contract as written, not by rendering both side by side.
- The guard is text recognition, not analysis. Residual: an object `v-bind="x"` is allowed in `src/ui` (the wrappers pass the caller's attributes on) and can carry any attribute there; a render function (`h(...)`) or a string built from pieces can still name a dangerous API the rules do not list; ESLint's `no-restricted-syntax` and the guard refuse the template forms (`v-bind="object"`, `:[name]`, `<component :is>`) in app code.
- **The navigation model, in the same words in web-react and web-vue.** The syntactic rules are the boundary: the sinks (`location`, `history`, `window.open`, a router push) are named in ONE wrapper file, `src/navigation.ts`, whose functions take the branded `SafeTarget` that `src/safeTarget.ts` (one validator, byte-identical in the two apps) returns; everywhere else there are no type assertions (except `as const`), overloads, `declare`s, mentions of the brand or of the validators' types, script files, or ambient declaration files beyond an exact list. The brand catches honest mistakes: code that forgets the validator does not compile (`test/safeTarget.types.test.ts`). Neither stops a developer who edits the validator, the wrapper file, the guard or the lint configuration: review does. Out of scope: a router `Link` / `router-link :to` (no router exists), `postMessage`, `window.name`, a sink reached through a string built at run time, and code inside third-party components. Residual: a `.vue` script's `any` values are not type-checked by the lint, which is why a `.vue` file cannot import a wrapper, so a value reaches a sink only through `linkTarget`/`appTarget`/`safeTarget`, which validate whatever they are given. The compiler also refuses an `any` at a wrapper (each wrapper is `<T extends SafeTarget>(target: T & NotAny<T>, ...)`, which turns the parameter into `never` for `any`), so the typed lint pass is a second net, not the only one.
- Navigation sinks: the rule is text recognition plus ESLint selectors, so a sink reached through a string built at run time (`el['hr' + 'ef']`), or one named inside a third-party component, can still escape it; the type brand covers only code that calls the wrappers. web-react has NO equivalent rule (its guard has `url-expression` and `blank-target`, but no rule for `location`, `window.open` or a router push); not changed here.
- `pnpm audit` runs in the root workflow's `audit` job (production dependencies only; the audit needs the registry and nothing re-runs it on a clock); the dependency deny list is the module check's.
- Dead catalog entries: an assembly WITHOUT web-vue still carries the 11 Vue catalog entries and the `ts6` catalog, unused. The root has ONE catalog file and the assembler does not merge per-module catalog fragments; web-react's `fast-check` and `zod` are the same "legitimately unused" case. No way to contribute them only when selected was found without a root change.
- `skipLibCheck` is on for this app (the base turns it off): `@testing-library/vue` 8.1.0 imports `type-fest` without declaring it, and vue-tsc stops with TS2307 (measured).
- `make lock` is not shipped: the lockfile is the repository's, generated after assembly, as for every module.
